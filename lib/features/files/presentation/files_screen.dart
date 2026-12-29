import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderSliver;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/theme/tokens.dart';
import '../../../core/format/formatters.dart';
import '../../../core/platform/app_platform.dart';
import '../../../core/platform/desktop_input.dart';
import '../../../core/widgets/common.dart';
import '../../../core/widgets/selection_bar.dart';
import '../../../infrastructure/storage/preferences.dart';
import '../../drive/data/drive_repository.dart';
import '../../drive/data/drive_sync.dart';
import '../../drive/data/forward_origin.dart';
import '../../drive/domain/drive_models.dart';
import '../data/browse_preferences.dart';
import 'file_actions.dart';
import 'file_selection_bar.dart';
import 'file_tiles.dart';

/// The folder browser. `folderId == null` is the drive root.
class FilesScreen extends ConsumerStatefulWidget {
  const FilesScreen({
    super.key,
    this.folderId,
    this.highlight,
    this.private = false,
  });

  final String? folderId;

  /// Shown in Private, behind its lock: folders inside open there too, and
  /// the folder's way up and search, which reach beyond Private, are left
  /// out. Out of Private, folders in it don't show, and one opened by its
  /// id says it is in Private.
  final bool private;

  /// The id of a file to point out on arrival, from Show in folder: its
  /// row is brought into view and tinted for a moment.
  final String? highlight;

  /// How long a pointed-out row stays tinted before it fades: long enough
  /// to be seen once a long folder has brought it into view.
  @visibleForTesting
  static const highlightFor = Duration(seconds: 3);

  @override
  ConsumerState<FilesScreen> createState() => _FilesScreenState();
}

class _FilesScreenState extends ConsumerState<FilesScreen> {
  /// Selected files and folders, by id.
  final Set<String> _files = {};
  final Set<String> _folders = {};

  /// Select was picked from the menu, so the screen is selecting before
  /// anything is.
  bool _selectMode = false;

  /// Whether the screen is selecting: its bar shows the count and the
  /// actions, and each row a check, and a click adds a row or takes it out.
  /// On a computer one item picked with a plain click is only highlighted,
  /// as in Finder, and selecting starts with a second, or with Select. It
  /// then lasts while anything is picked, down to the last one.
  bool get _selecting =>
      _selectMode || _count > (AppPlatform.isDesktop ? 1 : 0) || (_many && _count > 0);

  int get _count => _files.length + _folders.length;

  /// Two or more were picked since nothing was.
  bool _many = false;

  /// Whether anything is picked, highlighted or selected.
  bool get _picking => _files.isNotEmpty || _folders.isNotEmpty;

  /// Tells the shell whether this folder is selecting, so its bar makes way
  /// for the selection's. Kept from the start, for when the screen goes.
  late final SelectionActive _selectionActive;

  /// Said in the same turn as the change, so the shell's bar and this one
  /// never show together.
  void _publish() {
    if (_count > 1) _many = true;
    if (_count == 0) _many = false;
    _selectionActive.set(_selecting);
  }

  void _clearSelection() {
    setState(() {
      _selectMode = false;
      _files.clear();
      _folders.clear();
    });
    _publish();
  }

  void _startSelecting() {
    setState(() => _selectMode = true);
    _publish();
  }

  void _toggleFile(DriveFile file) {
    setState(() {
      if (!_files.remove(file.id)) _files.add(file.id);
    });
    _publish();
  }

  void _toggleFolder(DriveFolder folder) {
    setState(() {
      if (!_folders.remove(folder.id)) _folders.add(folder.id);
    });
    _publish();
  }

  /// What shows, top to bottom, as `f:` and `d:` and an id, for a run
  /// picked with Shift.
  List<String> _order = const [];

  /// The row last clicked, where a Shift-click's run starts.
  String? _anchor;

  /// On a computer a click selects a row and a double-click opens it.
  final _doubleClick = DoubleClick();

  /// Selects [file] or [folder] alone, as a plain click on a computer does.
  void _selectOnly({String? file, String? folder}) {
    setState(() {
      _selectMode = false;
      _files
        ..clear()
        ..addAll([?file]);
      _folders
        ..clear()
        ..addAll([?folder]);
    });
    _publish();
  }

  /// Selects everything from the last row clicked to [to], both included.
  void _selectRun(String to) {
    final from = _order.indexOf(_anchor!);
    final end = _order.indexOf(to);
    if (from < 0 || end < 0) return;
    setState(() {
      for (final key in _order.sublist(math.min(from, end), math.max(from, end) + 1)) {
        (key.startsWith('d:') ? _folders : _files).add(key.substring(2));
      }
    });
    _publish();
  }

  /// The keyboard on a computer: Cmd or Ctrl with A to select everything,
  /// Escape to stop selecting, Delete (Cmd-Backspace on a Mac) to move
  /// what is selected to the trash, F2 to rename it and Enter to open it,
  /// Cmd-Up or Alt-Up for the folder above, Cmd or Ctrl with F to search,
  /// with R (or F5) to read the channel again, and with Shift-N for a new
  /// folder.
  Widget _withKeys(
    FolderContents? data,
    ({List<DriveFile> files, List<DriveFolder> folders}) picked,
    Widget child,
  ) {
    if (!AppPlatform.isDesktop) return child;
    const command = DesktopInput.command;
    final one = picked.files.length + picked.folders.length == 1;
    void trash() {
      if (picked.files.isEmpty && picked.folders.isEmpty) return;
      unawaited(FileActions.delete(context, ref, files: picked.files, folders: picked.folders));
    }

    void rename() {
      if (!one) return;
      unawaited(
        picked.files.isNotEmpty
            ? FileActions.renameFile(context, ref, picked.files.single)
            : FileActions.renameFolder(context, ref, picked.folders.single),
      );
    }

    void open() {
      if (!one) return;
      final (file, folder) = (picked.files.firstOrNull, picked.folders.firstOrNull);
      _clearSelection();
      if (file != null) _openOrToggleFile(file);
      if (folder != null) _openFolder(folder);
    }

    void refresh() => unawaited(ref.read(driveSyncProvider.notifier).refresh());
    return CallbackShortcuts(
      bindings: {
        command(LogicalKeyboardKey.keyA): () {
          if (data != null) _selectAll(data);
        },
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (_selecting || _picking) _clearSelection();
        },
        for (final keys in DesktopInput.trash) keys: trash,
        const SingleActivator(LogicalKeyboardKey.f2): rename,
        const SingleActivator(LogicalKeyboardKey.enter): open,
        DesktopInput.up: () => Navigator.maybePop(context),
        command(LogicalKeyboardKey.keyF): _search,
        command(LogicalKeyboardKey.keyR): refresh,
        const SingleActivator(LogicalKeyboardKey.f5): refresh,
        command(LogicalKeyboardKey.keyN, shift: true): () => unawaited(
          FileActions.createFolder(context, ref, parentId: widget.folderId),
        ),
      },
      // The same from the Mac's menu bar, which takes the keys first.
      child: Actions(
        actions: {
          SelectAllTextIntent: CallbackAction<SelectAllTextIntent>(
            onInvoke: (_) => data == null ? null : _selectAll(data),
          ),
          FindIntent: CallbackAction<FindIntent>(onInvoke: (_) => _search()),
        },
        child: PageKeys(child: child),
      ),
    );
  }

  void _search() => context.push(
    widget.folderId == null
        ? '/search'
        : '/search?folder=${Uri.encodeQueryComponent(widget.folderId!)}',
  );

  void _selectAll(FolderContents data) {
    setState(() {
      _files.addAll(data.files.map((f) => f.id));
      _folders.addAll(data.folders.map((f) => f.id));
    });
    _publish();
  }

  /// How far down the screen a pointed-out row is brought, when it has to
  /// be brought at all.
  static const _highlightAt = 1 / 3;

  /// The file being pointed out. Its row keeps [_highlightKey] after the
  /// tint is gone, so the row is the same one while the tint fades out.
  String? _highlightId;
  bool _tinted = false;
  bool _scrolledToHighlight = false;
  Timer? _highlightTimer;
  final _highlightKey = GlobalKey();
  final _filesListKey = GlobalKey();
  final _forwardedListKey = GlobalKey();
  final _scroll = ScrollController();

  /// What the search above the Forwarded files is looking for.
  final _forwardedSearch = TextEditingController();
  String _forwardedQuery = '';

  @override
  void initState() {
    super.initState();
    _selectionActive = ref.read(selectionActiveProvider.notifier);
    _startHighlight();
  }

  @override
  void didUpdateWidget(FilesScreen old) {
    super.didUpdateWidget(old);
    // Showing this folder again for another file keeps this screen, so the
    // new file is pointed out here.
    if (widget.highlight != old.highlight) _startHighlight();
  }

  @override
  void dispose() {
    // A folder left while selecting, by its breadcrumbs, gives the shell its
    // bar back. Nothing may change while screens are being taken down, so
    // that waits for the end of the frame.
    if (_selecting) {
      final active = _selectionActive;
      WidgetsBinding.instance.addPostFrameCallback((_) => active.set(false));
    }
    _highlightTimer?.cancel();
    _scroll.dispose();
    _forwardedSearch.dispose();
    super.dispose();
  }

  void _startHighlight() {
    _highlightTimer?.cancel();
    _highlightId = widget.highlight;
    _tinted = false;
    _scrolledToHighlight = false;
  }

  /// Brings the pointed-out row into view and tints it. The tint goes on
  /// once the folder has been read rather than when the screen opens, so a
  /// slow first read doesn't use up its moment. On a computer the file is
  /// highlighted besides, as Show in Finder leaves it, until the next click.
  /// A file that isn't here, among [data]'s files or the [forwarded] ones,
  /// leaves the folder as it is, with nothing tinted.
  void _showHighlight(FolderContents data, List<DriveFile> forwarded) {
    if (!mounted) return;
    final id = _highlightId;
    final index = data.files.indexWhere((f) => f.id == id);
    if (id == null || (index < 0 && !forwarded.any((f) => f.id == id))) return;
    setState(() => _tinted = true);
    if (AppPlatform.isDesktop) _selectOnly(file: id);
    _highlightTimer?.cancel();
    _highlightTimer = Timer(FilesScreen.highlightFor, () {
      if (mounted) setState(() => _tinted = false);
    });
    // Rows and cards are built only near the screen, so in a long folder
    // the file's may not exist yet: jump to about where it is, then ease it
    // into place once it has been built.
    final offset = _highlightKey.currentContext != null
        ? null
        : index >= 0
        ? _offsetOf(_filesListKey, index, data.files.length)
        : _offsetOf(_forwardedListKey, forwarded.indexWhere((f) => f.id == id), forwarded.length);
    if (offset == null || !_scroll.hasClients) {
      _easeToHighlight();
      return;
    }
    final position = _scroll.position;
    _scroll.jumpTo(
      (offset - position.viewportDimension * _highlightAt).clamp(
        0.0,
        position.maxScrollExtent,
      ),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) => _easeToHighlight());
  }

  /// About where the file at [index] of [count] starts, in the list or the
  /// grid under [list]: as far into the files' sliver as it is down their order. The
  /// sliver knows where it begins and how long it is, from the rows it has
  /// built, so this holds at any text size; in a grid it lands within a row
  /// of the card, which easing then brings in.
  double? _offsetOf(GlobalKey list, int index, int count) {
    final sliver = list.currentContext?.findRenderObject();
    if (sliver is! RenderSliver || sliver.geometry == null || count == 0) return null;
    return sliver.constraints.precedingScrollExtent + sliver.geometry!.scrollExtent * index / count;
  }

  /// Eases the pointed-out row onto the screen. A row already wholly on
  /// it stays where it is, so the list doesn't shift under the person.
  void _easeToHighlight() {
    final row = _highlightKey.currentContext;
    if (row == null || _whollyInView(row)) return;
    Scrollable.ensureVisible(
      row,
      alignment: _highlightAt,
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOut,
    );
  }

  bool _whollyInView(BuildContext row) {
    final box = row.findRenderObject();
    final view = Scrollable.maybeOf(row)?.context.findRenderObject();
    if (box is! RenderBox || view is! RenderBox || !box.hasSize) return false;
    final rect = box.localToGlobal(Offset.zero) & box.size;
    final visible = view.localToGlobal(Offset.zero) & view.size;
    return rect.top >= visible.top && rect.bottom <= visible.bottom;
  }

  @override
  Widget build(BuildContext context) {
    final folderId = widget.folderId;
    if (!widget.private && folderId != null) {
      final inPrivate = ref.watch(
        folderInfoProvider(folderId).select((f) => f.value?.inPrivate ?? false),
      );
      if (inPrivate) return _InPrivate(folderId: folderId);
    }
    final contents = ref.watch(folderContentsProvider(widget.folderId));
    final prefs = ref.watch(browsePreferencesProvider);
    final crumbs =
        ref.watch(breadcrumbsProvider(widget.folderId)).value ?? const [];
    final title = widget.folderId == null
        ? 'Files'
        : (crumbs.isNotEmpty ? crumbs.last.name : '');
    final data = _outOfPrivate(contents.value)?.sorted(prefs.sort);
    // A selection stays on its tab: the shell, switching tabs, says nothing
    // is selecting, and the selection goes.
    ref.listen<bool>(selectionActiveProvider, (_, active) {
      if (!active && _selecting) _clearSelection();
    });

    // Drop selections that vanished (deleted elsewhere, moved away). The
    // shell hears of it once this frame is built, since nothing may change
    // while it is being built.
    if (data != null && (_files.isNotEmpty || _folders.isNotEmpty)) {
      _files.retainWhere((id) => data.files.any((f) => f.id == id));
      _folders.retainWhere((id) => data.folders.any((f) => f.id == id));
      if (!_selecting) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _publish();
        });
      }
    }
    final picked = _picked(data);
    // At the root, what came in without a manifest waits in its own section,
    // so the other rows are the rest.
    final allForwarded = widget.folderId == null && data != null
        ? data.files.where((f) => f.adopted).toList()
        : const <DriveFile>[];
    final forwarded = _forwardedQuery.isEmpty
        ? allForwarded
        : allForwarded.where((f) => forwardedMatches(f, _forwardedQuery)).toList();
    final shown = forwarded.isEmpty || data == null
        ? data
        : FolderContents(
            folders: data.folders,
            files: data.files.where((f) => !f.adopted).toList(),
          );
    if (shown != null && _highlightId != null && !_scrolledToHighlight) {
      _scrolledToHighlight = true;
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _showHighlight(shown, forwarded),
      );
    }

    // By type the folders come first of all, so what was forwarded goes last.
    final foldersFirst = prefs.sort.field == SortField.type && (shown?.folders.isNotEmpty ?? false);
    _order = [
      if (!foldersFirst)
        for (final file in forwarded) 'f:${file.id}',
      if (shown != null) ...[
        for (final folder in shown.folders) 'd:${folder.id}',
        for (final file in shown.files) 'f:${file.id}',
      ],
      if (foldersFirst)
        for (final file in forwarded) 'f:${file.id}',
    ];
    final forwardedSection = [
      if (allForwarded.isNotEmpty)
        ..._forwardedSlivers(
          forwarded,
          of: allForwarded.length,
          grid: prefs.viewMode == ViewMode.grid,
          first: !foldersFirst,
        ),
    ];
    final afterForwarded = allForwarded.isNotEmpty && !foldersFirst;
    return _withKeys(data, picked, PopScope(
      canPop: !_selecting,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _clearSelection();
      },
      child: Scaffold(
        appBar: _selecting
            ? selectionAppBar(
                context,
                count: picked.files.length + picked.folders.length,
                bytes: picked.files.fold(0, (sum, f) => sum + f.size),
                onClear: _clearSelection,
              )
            : AppBar(
                toolbarHeight: widget.folderId == null ? 64 : kToolbarHeight,
                title: Text(
                  title,
                  overflow: TextOverflow.ellipsis,
                  style: widget.folderId == null
                      ? context.text.headlineSmall
                      : null,
                ),
                actions: [
                  // Pull-to-refresh needs a finger; a computer has a button.
                  if (AppPlatform.isDesktop)
                    IconButton(
                      onPressed: () => ref.read(driveSyncProvider.notifier).refresh(),
                      icon: const Icon(Icons.refresh_rounded),
                      tooltip: 'Refresh',
                    ),
                  if (!widget.private)
                    IconButton(
                      onPressed: _search,
                      icon: const Icon(Icons.search_rounded),
                      tooltip: 'Search',
                    ),
                  IconButton(
                    onPressed: () => ref
                        .read(browsePreferencesProvider.notifier)
                        .toggleViewMode(),
                    icon: Icon(
                      prefs.viewMode == ViewMode.list
                          ? Icons.grid_view_rounded
                          : Icons.view_agenda_outlined,
                    ),
                    tooltip: prefs.viewMode == ViewMode.list
                        ? 'Grid view'
                        : 'List view',
                  ),
                  _SortButton(sort: prefs.sort),
                  PopupMenuButton<_FilesMenu>(
                    tooltip: 'More',
                    onSelected: (choice) {
                      switch (choice) {
                        case _FilesMenu.select:
                          _startSelecting();
                        case _FilesMenu.trash:
                          context.push('/trash');
                      }
                    },
                    itemBuilder: (_) => [
                      const PopupMenuItem(
                        value: _FilesMenu.select,
                        child: Text('Select'),
                      ),
                      if (widget.folderId == null)
                        const PopupMenuItem(
                          value: _FilesMenu.trash,
                          child: Text('Trash'),
                        ),
                    ],
                  ),
                  const SizedBox(width: 4),
                ],
              ),
        bottomNavigationBar: _selecting
            ? fileSelectionActions(
                context,
                ref,
                files: picked.files,
                folders: picked.folders,
                onDone: _clearSelection,
                onSelectAll: () {
                  if (data != null) _selectAll(data);
                },
                allSelected:
                    data != null &&
                    data.files.every((f) => _files.contains(f.id)) &&
                    data.folders.every((f) => _folders.contains(f.id)),
              )
            : null,
        // On a computer New sits in the sidebar.
        floatingActionButton: _selecting || AppPlatform.isDesktop
            ? null
            : FloatingActionButton(
                heroTag: widget.private
                    ? 'private-fab-${widget.folderId}'
                    : 'files-fab-${widget.folderId}',
                onPressed: () => FileActions.showCreateSheet(
                  context,
                  ref,
                  folderId: widget.folderId,
                ),
                tooltip: 'New',
                child: const Icon(Icons.add_rounded),
              ),
        body: RefreshIndicator(
          onRefresh: () => ref.read(driveSyncProvider.notifier).refresh(),
          child: CustomScrollView(
            controller: _scroll,
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              if (widget.folderId != null && !widget.private)
                SliverToBoxAdapter(child: _Breadcrumbs(crumbs: crumbs)),
              if (data == null)
                const SliverFillRemaining(
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (data.isEmpty)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: EmptyState(
                    title: widget.folderId == null
                        ? 'Nothing here yet'
                        : 'This folder is empty',
                    message: AppPlatform.isDesktop
                        ? 'Drop files and folders here to upload them, or use New to make a folder.'
                        : 'Upload files, or tap New to make a folder.',
                    action: FilledButton(
                      onPressed: () => FileActions.upload(
                        context,
                        ref,
                        folderId: widget.folderId,
                      ),
                      child: const Text('Upload files'),
                    ),
                  ),
                )
              else ...[
                SliverToBoxAdapter(child: _Summary(contents: data)),
                if (!foldersFirst) ...forwardedSection,
                if (prefs.viewMode == ViewMode.list)
                  ..._listSlivers(shown!, afterForwarded: afterForwarded)
                else
                  ..._gridSlivers(shown!, afterForwarded: afterForwarded),
                if (foldersFirst) ...forwardedSection,
                // Room for New to float over, or while selecting, when New
                // is gone and the bar below takes its place, a margin.
                SliverToBoxAdapter(
                  child: SizedBox(height: _selecting || AppPlatform.isDesktop ? Space.xxl : 112),
                ),
              ],
            ],
          ),
        ),
      ),
    ));
  }

  /// The first label sits close under the summary line.
  static const _firstHeader = EdgeInsets.fromLTRB(
    Space.gutter,
    Space.s,
    Space.m,
    Space.s,
  );

  void _openFolder(DriveFolder folder) => context.push(
    widget.private ? '/private/${folder.id}' : '/files/${folder.id}',
  );

  /// [contents] without the folders in Private, out of it; in Private,
  /// everything inside is private, and shows.
  FolderContents? _outOfPrivate(FolderContents? contents) {
    if (contents == null || widget.private) return contents;
    if (!contents.folders.any((f) => f.inPrivate)) return contents;
    return FolderContents(
      folders: [
        for (final folder in contents.folders)
          if (!folder.inPrivate) folder,
      ],
      files: contents.files,
    );
  }

  void _onFolderTap(DriveFolder folder) {
    final key = 'd:${folder.id}';
    if (DesktopInput.runClick && _anchor != null) return _selectRun(key);
    _anchor = key;
    if (DesktopInput.addingClick) return _toggleFolder(folder);
    if (AppPlatform.isDesktop && !_selecting) {
      if (!_doubleClick.on(key)) return _selectOnly(folder: folder.id);
      _clearSelection();
      return _openFolder(folder);
    }
    _selecting ? _toggleFolder(folder) : _openFolder(folder);
  }

  void _onFileTap(DriveFile file) {
    final key = 'f:${file.id}';
    if (DesktopInput.runClick && _anchor != null) return _selectRun(key);
    _anchor = key;
    if (DesktopInput.addingClick) return _toggleFile(file);
    if (AppPlatform.isDesktop && !_selecting) {
      if (!_doubleClick.on(key)) return _selectOnly(file: file.id);
      _clearSelection();
      return unawaited(FileActions.open(context, ref, file, from: 'folder:${widget.folderId ?? ''}'));
    }
    _openOrToggleFile(file);
  }

  void _openOrToggleFile(DriveFile file) => _selecting
      ? _toggleFile(file)
      : FileActions.open(
          context,
          ref,
          file,
          from: 'folder:${widget.folderId ?? ''}',
        );

  /// From this many forwarded files on, a search sits above them.
  static const _forwardedSearchFrom = 10;

  /// The files that came in without a manifest, under their own header with
  /// Move all and Keep here, the way the rest of the root is laid out in
  /// list or [grid] view. Each row says who it came from. The two actions
  /// are quiet, in text-2, since New already carries the accent here. Once
  /// there are many, a search narrows [forwarded] out of the [of] there
  /// are, and the two actions take what it found.
  List<Widget> _forwardedSlivers(
    List<DriveFile> forwarded, {
    required int of,
    required bool grid,
    required bool first,
  }) {
    final repository = ref.read(driveRepositoryProvider);
    final count = Formatters.count(forwarded.length, 'file');
    final searching = _forwardedQuery.isNotEmpty;
    Widget action(String label, VoidCallback onPressed) => TextButton(
      style: TextButton.styleFrom(
        foregroundColor: context.colors.text2,
        minimumSize: const Size(0, 32),
        padding: const EdgeInsets.symmetric(horizontal: Space.s),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      onPressed: onPressed,
      child: Text(label),
    );
    return [
      SliverToBoxAdapter(
        child: SectionHeader(
          searching
              ? 'Forwarded · ${Formatters.number(forwarded.length)} of ${Formatters.number(of)}'
              : 'Forwarded · ${Formatters.number(of)}',
          padding: first ? _firstHeader : null,
          trailing: forwarded.isEmpty
              ? null
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    action(
                      searching ? 'Move these' : 'Move all',
                      () => FileActions.move(context, ref, files: forwarded),
                    ),
                    const SizedBox(width: Space.s),
                    action(
                      searching ? 'Keep these' : 'Keep here',
                      () => FileActions.guarded(
                        context,
                        () => repository.keepAtRoot(forwarded),
                        success: 'Kept $count in My Drive',
                      ),
                    ),
                  ],
                ),
        ),
      ),
      if (of >= _forwardedSearchFrom || searching)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(Space.gutter, 0, Space.gutter, Space.s),
            child: TextField(
              controller: _forwardedSearch,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                isDense: true,
                hintText: 'Search forwarded files',
                prefixIcon: const Icon(Icons.search_rounded),
                suffixIcon: searching
                    ? IconButton(
                        tooltip: 'Clear search',
                        icon: const Icon(Icons.close_rounded),
                        onPressed: () {
                          _forwardedSearch.clear();
                          setState(() => _forwardedQuery = '');
                        },
                      )
                    : null,
              ),
              onChanged: (text) => setState(() => _forwardedQuery = text.trim()),
            ),
          ),
        ),
      if (searching && forwarded.isEmpty)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(Space.gutter, Space.s, Space.gutter, Space.l),
            child: Text(
              'No forwarded file has "$_forwardedQuery" in its name.',
              style: context.text.bodyMedium,
            ),
          ),
        ),
      if (grid)
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: Space.l),
          sliver: SliverGrid.builder(
            key: _forwardedListKey,
            gridDelegate: _fileGridDelegate,
            itemCount: forwarded.length,
            itemBuilder: (context, index) {
              final file = forwarded[index];
              final pointed = file.id == _highlightId;
              return FileGridCard(
                key: pointed ? _highlightKey : null,
                file: file,
                highlighted: pointed && _tinted,
                selected: _files.contains(file.id),
                selecting: _selecting,
                onTap: () => _onFileTap(file),
                onLongPress: () => _toggleFile(file),
                onMore: () => FileActions.showFileSheet(context, ref, file),
              );
            },
          ),
        )
      else
        SliverList.builder(
          key: _forwardedListKey,
          itemCount: forwarded.length,
          itemBuilder: (context, index) {
            final file = forwarded[index];
            final pointed = file.id == _highlightId;
            return _ForwardedTile(
              key: pointed ? _highlightKey : null,
              file: file,
              highlighted: pointed && _tinted,
              selected: _files.contains(file.id),
              selecting: _selecting,
              onTap: () => _onFileTap(file),
              onLongPress: () => _toggleFile(file),
              onMore: () => FileActions.showFileSheet(context, ref, file),
            );
          },
        ),
    ];
  }

  static const _fileGridDelegate = SliverGridDelegateWithMaxCrossAxisExtent(
    maxCrossAxisExtent: 200,
    childAspectRatio: 0.8,
    crossAxisSpacing: Space.m,
    mainAxisSpacing: Space.l,
  );

  /// The folders and files of this folder. With [afterForwarded], the
  /// Forwarded section sits above, so both groups keep their headers and
  /// the first follows that section's spacing.
  /// The rows. On a computer they are a table: folders, then files, each
  /// on one line under labels that sort it.
  List<Widget> _listSlivers(FolderContents data, {bool afterForwarded = false}) => [
    if (AppPlatform.isDesktop)
      SliverToBoxAdapter(
        child: FileColumnsHeader(
          sort: ref.watch(browsePreferencesProvider).sort,
          onSort: ref.read(browsePreferencesProvider.notifier).sortBy,
        ),
      ),
    if (!AppPlatform.isDesktop && data.folders.isNotEmpty && (data.files.isNotEmpty || afterForwarded))
      SliverToBoxAdapter(
        child: SectionHeader(
          'Folders',
          padding: afterForwarded ? null : _firstHeader,
        ),
      ),
    SliverList.builder(
      itemCount: data.folders.length,
      itemBuilder: (context, index) {
        final folder = data.folders[index];
        return FolderListTile(
          folder: folder,
          columns: AppPlatform.isDesktop,
          selected: _folders.contains(folder.id),
          selecting: _selecting,
          onTap: () => _onFolderTap(folder),
          onLongPress: () => _toggleFolder(folder),
          onMore: () => FileActions.showFolderSheet(context, ref, folder),
        );
      },
    ),
    if (!AppPlatform.isDesktop && data.files.isNotEmpty && (data.folders.isNotEmpty || afterForwarded))
      const SliverToBoxAdapter(child: SectionHeader('Files')),
    SliverList.builder(
      key: _filesListKey,
      itemCount: data.files.length,
      itemBuilder: (context, index) {
        final file = data.files[index];
        final pointed = file.id == _highlightId;
        return FileListTile(
          key: pointed ? _highlightKey : null,
          file: file,
          columns: AppPlatform.isDesktop,
          highlighted: pointed && _tinted,
          selected: _files.contains(file.id),
          selecting: _selecting,
          onTap: () => _onFileTap(file),
          onLongPress: () => _toggleFile(file),
          onMore: () => FileActions.showFileSheet(context, ref, file),
        );
      },
    ),
  ];

  List<Widget> _gridSlivers(FolderContents data, {bool afterForwarded = false}) => [
    if (data.folders.isNotEmpty) ...[
      SliverToBoxAdapter(
        child: SectionHeader(
          'Folders',
          padding: afterForwarded ? null : _firstHeader,
        ),
      ),
      SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: Space.l),
        sliver: SliverGrid.builder(
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 240,
            mainAxisExtent: 52,
            crossAxisSpacing: Space.s,
            mainAxisSpacing: Space.s,
          ),
          itemCount: data.folders.length,
          itemBuilder: (context, index) {
            final folder = data.folders[index];
            return FolderGridCard(
              folder: folder,
              selected: _folders.contains(folder.id),
              selecting: _selecting,
              onTap: () => _onFolderTap(folder),
              onLongPress: () => _toggleFolder(folder),
              onMore: () => FileActions.showFolderSheet(context, ref, folder),
            );
          },
        ),
      ),
    ],
    if (data.files.isNotEmpty) ...[
      if (data.folders.isNotEmpty || afterForwarded)
        const SliverToBoxAdapter(child: SectionHeader('Files')),
      SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: Space.l),
        sliver: SliverGrid.builder(
          key: _filesListKey,
          gridDelegate: _fileGridDelegate,
          itemCount: data.files.length,
          itemBuilder: (context, index) {
            final file = data.files[index];
            final pointed = file.id == _highlightId;
            return FileGridCard(
              key: pointed ? _highlightKey : null,
              file: file,
              highlighted: pointed && _tinted,
              selected: _files.contains(file.id),
              selecting: _selecting,
              onTap: () => _onFileTap(file),
              onLongPress: () => _toggleFile(file),
              onMore: () => FileActions.showFileSheet(context, ref, file),
            );
          },
        ),
      ),
    ],
  ];

  /// The selected files and folders among [data], in its order.
  ({List<DriveFile> files, List<DriveFolder> folders}) _picked(
    FolderContents? data,
  ) => (
    files: data?.files.where((f) => _files.contains(f.id)).toList() ?? [],
    folders: data?.folders.where((f) => _folders.contains(f.id)).toList() ?? [],
  );
}

/// Whether forwarded [file] is one [query] looks for: every word of it is
/// in the file's name, in any case.
@visibleForTesting
bool forwardedMatches(DriveFile file, String query) {
  final name = file.name.toLowerCase();
  return query.toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).every(name.contains);
}

enum _FilesMenu { select, trash }

/// A row under Forwarded: the file, and who it came from in place of its
/// size. It reads 'from Selam Tesfaye' once Telegram has said, 'Sent from
/// Telegram' for media the account posted itself, and 'Forwarded' while
/// the origin loads or when it isn't known.
class _ForwardedTile extends ConsumerWidget {
  const _ForwardedTile({
    super.key,
    required this.file,
    required this.selected,
    required this.selecting,
    required this.onTap,
    required this.onLongPress,
    required this.onMore,
    this.highlighted = false,
  });

  final DriveFile file;
  final bool selected;
  final bool selecting;

  /// Pointed out for a moment, after Show in folder.
  final bool highlighted;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final VoidCallback onMore;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final origin = ref.watch(forwardOriginProvider(file.id)).value;
    final from = switch (origin) {
      (forwarded: true, name: final name?) => 'from $name',
      (forwarded: false, name: _) => 'Sent from Telegram',
      _ => 'Forwarded',
    };
    return FileListTile(
      file: file,
      subtitle: '$from · ${Formatters.date(file.createdAt)}',
      highlighted: highlighted,
      selected: selected,
      selecting: selecting,
      onTap: onTap,
      onLongPress: onLongPress,
      onMore: onMore,
    );
  }
}

class _Summary extends StatelessWidget {
  const _Summary({required this.contents});

  final FolderContents contents;

  @override
  Widget build(BuildContext context) {
    final parts = [
      if (contents.folders.isNotEmpty)
        Formatters.count(contents.folders.length, 'folder'),
      if (contents.files.isNotEmpty)
        Formatters.count(contents.files.length, 'file'),
      if (contents.files.isNotEmpty) Formatters.bytes(contents.totalBytes),
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        Space.gutter,
        0,
        Space.gutter,
        Space.s,
      ),
      child: Text(
        parts.join(' · '),
        style: context.text.bodySmall?.copyWith(fontFeatures: tabularFigures),
      ),
    );
  }
}

/// A folder in Private, opened from outside it by its id: from a link or
/// an old notification, say. It opens in Private, behind the lock.
class _InPrivate extends StatelessWidget {
  const _InPrivate({required this.folderId});

  final String folderId;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(),
      body: EmptyState(
        icon: Icons.lock_outline_rounded,
        title: 'This folder is in Private',
        action: FilledButton(
          onPressed: () => context.push('/private/$folderId'),
          child: const Text('Open in Private'),
        ),
      ),
    );
  }
}

class _Breadcrumbs extends StatelessWidget {
  const _Breadcrumbs({required this.crumbs});

  final List<DriveFolder> crumbs;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final entries = <(String label, String location)>[
      ('Files', '/files'),
      for (final folder in crumbs) (folder.name, '/files/${folder.id}'),
    ];
    return SizedBox(
      height: 36,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        reverse: true,
        padding: const EdgeInsets.symmetric(horizontal: Space.m),
        itemCount: entries.length,
        separatorBuilder: (_, _) =>
            Icon(Icons.chevron_right_rounded, size: 16, color: colors.text3),
        itemBuilder: (context, reversedIndex) {
          final index = entries.length - 1 - reversedIndex;
          final (label, location) = entries[index];
          final isLast = index == entries.length - 1;
          return Center(
            child: InkWell(
              borderRadius: BorderRadius.circular(Radii.thumb),
              onTap: isLast ? null : () => context.go(location),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: Space.s,
                  vertical: Space.xs,
                ),
                child: Text(
                  label,
                  style: context.text.bodyMedium?.copyWith(
                    color: isLast ? colors.text : colors.text2,
                    fontWeight: isLast ? FontWeight.w600 : FontWeight.w400,
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _SortButton extends ConsumerWidget {
  const _SortButton({required this.sort});

  final SortOrder sort;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return PopupMenuButton<SortField>(
      tooltip: 'Sort',
      icon: const Icon(Icons.sort_rounded),
      onSelected: (field) =>
          ref.read(browsePreferencesProvider.notifier).sortBy(field),
      itemBuilder: (context) => [
        for (final field in SortField.values)
          PopupMenuItem(
            value: field,
            child: Row(
              children: [
                SizedBox(
                  width: 28,
                  child: field == sort.field
                      ? Icon(
                          sort.descending
                              ? Icons.arrow_downward_rounded
                              : Icons.arrow_upward_rounded,
                          size: 18,
                        )
                      : null,
                ),
                Text(field.label),
              ],
            ),
          ),
      ],
    );
  }
}
