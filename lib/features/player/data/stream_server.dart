import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:handy_tdlib/api.dart' as td;

import '../../../infrastructure/database/app_database.dart' show PartRow;
import '../../../infrastructure/network/network_status.dart';
import '../../../infrastructure/storage/device_storage.dart';
import '../../../infrastructure/telegram/telegram_client.dart';
import '../../drive/data/drive_repository.dart';
import '../../drive/domain/drive_models.dart';
import '../../transfers/data/transfer_queue.dart';

/// Serves drive files over HTTP on the phone's own loopback address, reading
/// each byte range from Telegram only when the player asks for it. That is
/// how a video starts in a second instead of after a full download, and why
/// seeking jumps straight to the middle. Split files play straight through
/// their parts.
///
/// TDLib is asked for what is read and little more. A range with an end
/// gets exactly its bytes, which is how the PDF reader pulls a page at a
/// time. A range that runs to the end of the file, the way a player reads,
/// gets a window of read-ahead on mobile data that moves along as playing
/// does, and the whole rest of the file on Wi-Fi. A few seconds after the
/// last reader of a file hangs up, TDLib stops fetching it, unless a
/// download in Transfers needs it; what it has fetched stays on the phone.
///
/// Only this app can use it: it listens on 127.0.0.1 and every URL carries
/// a random token made fresh each launch. Android's file picker, which runs
/// in Telegrive's own picker process, learns the port and token from
/// [endpoint] through a file only this app can read.
///
/// That token opens every file, so it never leaves the app. A video handed
/// to another app is read through [shareUrlFor] instead: a listener of its
/// own, on its own port and token, that serves that one file and goes away
/// when the other app has stopped reading.
class StreamServer {
  StreamServer(
    this._ref, {
    bool Function()? isMetered,
    bool Function(int tdFileId)? fetchingElsewhere,
    this._cancelGrace = const Duration(seconds: 3),
    this._sharedUnreadFor = const Duration(minutes: 5),
    this._sharedStalledFor = const Duration(minutes: 30),
  }) : _isMetered =
           isMetered ?? (() => _ref.read(networkStatusProvider).metered),
       _fetchingElsewhere =
           fetchingElsewhere ??
           ((id) => _ref.read(transferQueueProvider.notifier).isFetching(id)) {
    _ref.onDispose(() {
      for (final timer in _cancels.values) {
        timer.cancel();
      }
      _cancels.clear();
      final shared = _shared;
      _shared = null;
      shared?.idle?.cancel();
      unawaited(shared?.server.close(force: true));
      sharing.dispose();
    });
  }

  final Ref _ref;
  final bool Function() _isMetered;
  final bool Function(int tdFileId) _fetchingElsewhere;

  /// How long TDLib's download of a file outlives its last reader. A player
  /// seeking closes one request and opens the next straight away, and the
  /// PDF reader asks for one block after another, so a short gap must not
  /// stop the download about to be needed.
  final Duration _cancelGrace;

  /// How long a stream handed to another app lasts with nobody reading it:
  /// time to choose the app, or to come back to it after closing it.
  final Duration _sharedUnreadFor;

  /// How long it lasts with a reader connected that takes nothing, which is
  /// a player left paused. The app stays awake for the stream, so that
  /// can't be for ever.
  final Duration _sharedStalledFor;
  final String _token = _randomToken();
  Future<HttpServer>? _server;

  /// The stream handed to another app; one at a time.
  _SharedStream? _shared;

  /// Whether a stream handed to another app is live, which is reason to
  /// keep the app running in the background.
  final ValueNotifier<bool> sharing = ValueNotifier(false);

  /// Requests reading each TDLib file right now.
  final Map<int, int> _readers = {};

  /// Downloads to stop once their file's grace period is over.
  final Map<int, Timer> _cancels = {};

  static const int _chunk = 512 * 1024;

  /// Read-ahead on mobile data: a few seconds of 4K video, several minutes
  /// of music.
  static const int _meteredWindow = 16 * 1024 * 1024;

  TelegramClient get _client => _ref.read(telegramClientProvider);
  DriveRepository get _repository => _ref.read(driveRepositoryProvider);

  /// The port this server listens on and the token every URL starts with,
  /// starting the server if it isn't running yet.
  Future<({int port, String token})> endpoint() async {
    final server = await (_server ??= _start());
    return (port: server.port, token: _token);
  }

  /// A URL the player, or the PDF reader, can read [file] from.
  Future<Uri> urlFor(DriveFile file) async {
    final (:port, :token) = await endpoint();
    return Uri(
      scheme: 'http',
      host: InternetAddress.loopbackIPv4.address,
      port: port,
      // The name's extension helps the player pick a format.
      pathSegments: [token, file.id, DeviceStorage.safeName(file.name)],
    );
  }

  /// A URL another app on this phone can read [file] from, and nothing else,
  /// in place of any stream handed over before. It lasts until [stopSharing],
  /// or until the other app has left it for [_sharedUnreadFor], or left it
  /// connected and taking nothing for [_sharedStalledFor].
  Future<Uri> shareUrlFor(DriveFile file) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final shared = _SharedStream(server, token: _randomToken(), fileId: file.id);
    final old = _shared;
    _shared = shared;
    old?.idle?.cancel();
    unawaited(old?.server.close(force: true));
    server.listen((request) => unawaited(_serveShared(shared, request)));
    _noteShared(shared);
    sharing.value = true;
    return Uri(
      scheme: 'http',
      host: InternetAddress.loopbackIPv4.address,
      port: server.port,
      pathSegments: [shared.token, DeviceStorage.safeName(file.name)],
    );
  }

  /// Ends the stream handed to another app, hanging up on it if it is
  /// still reading, which stops what TDLib is fetching for it.
  Future<void> stopSharing() async {
    final shared = _shared;
    if (shared == null) return;
    _shared = null;
    shared.idle?.cancel();
    sharing.value = false;
    await shared.server.close(force: true);
  }

  Future<void> _serveShared(_SharedStream shared, HttpRequest request) async {
    final segments = request.uri.pathSegments;
    final ours = segments.length == 2 && segments[0] == shared.token;
    if (!ours) return _handle(request, (_) => null);
    shared.readers++;
    _noteShared(shared);
    try {
      await _handle(request, (_) => shared.fileId, onBytes: () => _noteShared(shared));
    } finally {
      shared.readers--;
      _noteShared(shared);
    }
  }

  /// Something happened on [shared], so it has its full time left again.
  void _noteShared(_SharedStream shared) {
    if (!identical(_shared, shared)) return;
    shared.idle?.cancel();
    shared.idle = Timer(
      shared.readers > 0 ? _sharedStalledFor : _sharedUnreadFor,
      () => unawaited(stopSharing()),
    );
  }

  Future<HttpServer> _start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(
      (request) => unawaited(
        _handle(
          request,
          (segments) => segments.length >= 2 && segments[0] == _token ? segments[1] : null,
        ),
      ),
    );
    return server;
  }

  /// Answers [request], for the file [fileIdIn] finds in its path; [onBytes]
  /// hears each time the reader takes some.
  Future<void> _handle(
    HttpRequest request,
    String? Function(List<String> segments) fileIdIn, {
    void Function()? onBytes,
  }) async {
    final segments = request.uri.pathSegments;
    // The file picker asks this to tell a running app from a bridge file
    // left behind by one that has gone. Without the token it gets the 404
    // any stranger does.
    if (segments.length == 2 && segments[0] == _token && segments[1] == 'ping') {
      request.response.statusCode = HttpStatus.noContent;
      await _close(request.response);
      return;
    }
    final fileId = fileIdIn(segments);
    final file = fileId == null ? null : await _repository.fileById(fileId);
    if (file == null) {
      request.response.statusCode = HttpStatus.notFound;
      await _close(request.response);
      return;
    }
    await serve(request, file, onBytes: onBytes);
  }

  /// Answers a GET or HEAD [request] for [file] and closes the response:
  /// the whole file, or the range asked for, its parts joined when it is
  /// split, fetched from Telegram as it is read. [onBytes] hears each time
  /// the reader takes some. The drive in Finder and File Explorer reads
  /// through here too.
  Future<void> serve(HttpRequest request, DriveFile file, {void Function()? onBytes}) async {
    final response = request.response;
    try {
      final parts = await _repository.partsOf(file.id);
      if (parts.isEmpty) {
        response.statusCode = HttpStatus.notFound;
        return;
      }

      final total = file.size;
      var start = 0;
      var end = total - 1;
      // Without an end, the reader takes the file from there on as it needs
      // it, so how far ahead to fetch is this server's call.
      var openEnded = true;
      final range = RegExp(r'bytes=(\d*)-(\d*)')
          .firstMatch(request.headers.value(HttpHeaders.rangeHeader) ?? '');
      if (range != null) {
        final from = int.tryParse(range[1]!);
        final to = int.tryParse(range[2]!);
        if (from != null) {
          start = from;
          if (to != null) {
            end = math.min(to, total - 1);
            openEnded = false;
          }
        } else if (to != null) {
          // "bytes=-500": the last 500 bytes.
          start = math.max(0, total - to);
          openEnded = false;
        }
        if (start > end || start >= total) {
          response
            ..statusCode = HttpStatus.requestedRangeNotSatisfiable
            ..headers.set(HttpHeaders.contentRangeHeader, 'bytes */$total');
          return;
        }
        response
          ..statusCode = HttpStatus.partialContent
          ..headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes $start-$end/$total',
          );
      }
      response.headers
        ..contentType = ContentType.parse(file.mimeType)
        ..contentLength = end - start + 1
        ..set(HttpHeaders.acceptRangesHeader, 'bytes');
      if (request.method == 'HEAD' || total == 0) return;
      await _pipe(parts, start, end, response, openEnded: openEnded, onBytes: onBytes);
    } catch (e) {
      // Usually the player closing a connection to seek elsewhere.
      if (e is! HttpException && e is! SocketException) {
        debugPrint('[Stream] $e');
      }
    } finally {
      await _close(response);
    }
  }

  static Future<void> _close(HttpResponse response) async {
    try {
      await _whileThere(response, response.close());
    } catch (_) {}
  }

  /// How often a wait on the reader looks whether it is still there.
  static const Duration _lookEvery = Duration(milliseconds: 500);

  /// Whether the reader of [out] has hung up. Writing to a connection that
  /// was dropped doesn't say so: dart:io either takes the bytes and throws
  /// them away, or never finishes the flush.
  static bool _isGone(HttpResponse out) => out.connectionInfo == null;

  static const _hungUp = HttpException('The reader hung up');

  /// [work] on [out], given up with an [HttpException] once its reader has
  /// hung up. A player left paused keeps its connection, so it may take as
  /// long as it likes.
  static Future<void> _whileThere(HttpResponse out, Future<Object?> work) async {
    final done = Completer<void>();
    final look = Timer.periodic(_lookEvery, (_) {
      if (_isGone(out) && !done.isCompleted) done.completeError(_hungUp);
    });
    unawaited(
      work.then<void>(
        (_) {
          if (!done.isCompleted) done.complete();
        },
        onError: (Object e, StackTrace trace) {
          if (!done.isCompleted) done.completeError(e, trace);
        },
      ),
    );
    try {
      await done.future;
    } finally {
      look.cancel();
    }
  }

  /// Writes bytes [start]..[end] (inclusive) of a file made of [parts].
  Future<void> _pipe(
    List<PartRow> parts,
    int start,
    int end,
    HttpResponse out, {
    required bool openEnded,
    void Function()? onBytes,
  }) async {
    var base = 0;
    for (final part in parts) {
      final partEnd = base + part.size;
      if (end < base) break;
      if (start < partEnd) {
        final tdFile = await _repository.resolveTdFile(part);
        final from = math.max(start, base) - base;
        final to = math.min(end + 1, partEnd) - base;
        final whole = await wholeOnDisk(tdFile, part.size);
        if (whole != null) {
          await _whileThere(
            out,
            out.addStream(
              whole.openRead(from, to).map((bytes) {
                onBytes?.call();
                return bytes;
              }),
            ),
          );
        } else {
          await _pipePart(tdFile.id, from, to, out, openEnded: openEnded, onBytes: onBytes);
        }
      }
      base = partEnd;
    }
  }

  /// The file on this device holding all of [tdFile]'s [size] bytes, or
  /// null while TDLib has yet to fetch it. One whole already is read
  /// straight from disk: one uploaded from where it is on a computer is
  /// one TDLib won't read itself, since it lies outside TDLib's cache.
  @visibleForTesting
  static Future<File?> wholeOnDisk(td.File tdFile, int size) async {
    final local = tdFile.local;
    if (!local.isDownloadingCompleted || local.path.isEmpty) return null;
    final file = File(local.path);
    try {
      // A file changed since it went up isn't the one in the drive.
      return await file.length() == size ? file : null;
    } on FileSystemException {
      return null;
    }
  }

  /// Streams one part's bytes [from]..[to) as TDLib fetches them. TDLib is
  /// asked for the bytes up to `requestedUntil`, which moves along half a
  /// window before reading reaches it, so playing never waits on a request
  /// that hasn't been made.
  ///
  /// TDLib ends a download that Transfers is waiting on as soon as the
  /// same file is asked for with another offset or limit. So a player
  /// reading a file Transfers is fetching gets no window, since the whole
  /// file is coming down anyway, and a range with an end of such a file is
  /// asked for as Transfers asked, from the start to the end, and waits for
  /// that one download to reach it.
  Future<void> _pipePart(
    int fileId,
    int from,
    int to,
    HttpResponse out, {
    required bool openEnded,
    void Function()? onBytes,
  }) async {
    _readers[fileId] = (_readers[fileId] ?? 0) + 1;
    _cancels.remove(fileId)?.cancel();
    try {
      bool windowed() => _isMetered() && !_fetchingElsewhere(fileId);
      // 0 leaves TDLib to fetch to the end of the file.
      var window = openEnded ? (windowed() ? _meteredWindow : 0) : to - from;
      var position = from;
      var requestedUntil = window == 0 ? to : math.min(from + window, to);
      int limit() => window == 0 ? 0 : requestedUntil - position;

      await _fetchFrom(fileId, position, limit: limit(), openEnded: openEnded);
      while (position < to) {
        if (openEnded && window == 0 && windowed()) {
          // The phone moved onto mobile data while playing, or Transfers
          // stopped fetching the file: from here on only a window ahead is
          // fetched, not the rest of the file.
          window = _meteredWindow;
          requestedUntil = math.min(position + window, to);
          await _fetchFrom(
            fileId,
            position,
            limit: limit(),
            openEnded: openEnded,
          );
        } else if (window > 0 &&
            requestedUntil < to &&
            requestedUntil - position < window ~/ 2) {
          requestedUntil = math.min(position + window, to);
          await _fetchFrom(
            fileId,
            position,
            limit: limit(),
            openEnded: openEnded,
          );
        }
        final ready = await _waitForBytes(
          fileId,
          position,
          limit: limit(),
          openEnded: openEnded,
        );
        final count = math.min(math.min(ready, _chunk), to - position);
        final part = await _client.send<td.FilePart>(
          td.ReadFilePart(fileId: fileId, offset: position, count: count),
        );
        final bytes = base64Decode(part.data);
        if (bytes.isEmpty) continue;
        out.add(bytes);
        // Waits for the player to take them; throws once it hangs up.
        await _whileThere(out, out.flush());
        if (_isGone(out)) throw _hungUp;
        position += bytes.length;
        onBytes?.call();
      }
    } finally {
      _hangUp(fileId);
    }
  }

  /// One reader of [fileId] is done. When it was the last, TDLib's download
  /// of the file stops after [_cancelGrace], unless another reader has come
  /// along by then or a download in Transfers is fetching it.
  void _hangUp(int fileId) {
    // With the provider gone there is nothing left to stop.
    if (!_ref.mounted) return;
    final left = (_readers[fileId] ?? 1) - 1;
    if (left > 0) {
      _readers[fileId] = left;
      return;
    }
    _readers.remove(fileId);
    _cancels[fileId]?.cancel();
    _cancels[fileId] = Timer(_cancelGrace, () {
      _cancels.remove(fileId);
      if (_readers.containsKey(fileId) || _fetchingElsewhere(fileId)) return;
      unawaited(
        _client
            .send<td.Ok>(
              td.CancelDownloadFile(fileId: fileId, onlyIfPending: false),
            )
            .then<void>((_) {}, onError: (Object _) {}),
      );
    });
  }

  /// Points TDLib's download of [fileId] at [offset], at the highest
  /// priority, for [limit] bytes from there, or to the end with 0. A range
  /// with an end of a file Transfers is fetching keeps to the whole file
  /// from the start, which TDLib takes as the download already running.
  Future<void> _fetchFrom(
    int fileId,
    int offset, {
    required int limit,
    required bool openEnded,
  }) {
    final shared = !openEnded && _fetchingElsewhere(fileId);
    return _client.send<td.File>(
      td.DownloadFile(
        fileId: fileId,
        priority: 32,
        offset: shared ? 0 : offset,
        limit: shared ? 0 : limit,
        synchronous: false,
      ),
    );
  }

  /// How many bytes TDLib has at [offset], once it has any. [limit] and
  /// [openEnded] describe the reader's request, made again whenever the
  /// download has to be pointed back here.
  Future<int> _waitForBytes(
    int fileId,
    int offset, {
    required int limit,
    required bool openEnded,
  }) async {
    var stalledSince = DateTime.now();
    var nudged = DateTime.now();
    while (true) {
      final ready = await _client.send<td.FileDownloadedPrefixSize>(
        td.GetFileDownloadedPrefixSize(fileId: fileId, offset: offset),
      );
      if (ready.size > 0) return ready.size;

      final now = DateTime.now();
      // A download in Transfers brings the file down from its start, so
      // bytes far into it are on their way however long they take.
      if (_fetchingElsewhere(fileId)) stalledSince = now;
      if (now.difference(stalledSince) > const Duration(minutes: 2)) {
        throw TimeoutException('No data from Telegram');
      }
      // Another request for the same file may have moved TDLib's download
      // elsewhere; bring it back.
      if (now.difference(nudged) > const Duration(seconds: 2)) {
        nudged = now;
        await _fetchFrom(fileId, offset, limit: limit, openEnded: openEnded);
      }
      try {
        await _client.fileUpdates
            .firstWhere((f) => f.id == fileId)
            .timeout(const Duration(milliseconds: 400));
      } on TimeoutException {
        // Poll again.
      }
    }
  }

  static String _randomToken() {
    final random = math.Random.secure();
    return base64Url.encode(List.generate(18, (_) => random.nextInt(256)));
  }
}

/// A stream handed to another app, and how it stands.
class _SharedStream {
  _SharedStream(this.server, {required this.token, required this.fileId});

  final HttpServer server;
  final String token;
  final String fileId;

  /// Requests reading it right now.
  int readers = 0;

  /// Ends it when nothing has happened for long enough.
  Timer? idle;
}

final streamServerProvider = Provider<StreamServer>(StreamServer.new);
