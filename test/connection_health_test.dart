import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:handy_tdlib/api.dart' as td;
import 'package:telegrive/features/network/data/connection_health.dart';

void main() {
  const after = Duration(milliseconds: 50);
  late StreamController<td.ConnectionState> states;
  late StreamController<bool> network;
  late ConnectionHealthTracker tracker;
  late List<ConnectionHealth> seen;

  /// A test on a clock of its own, so that how busy the computer is doesn't
  /// matter: [settle] lets what was sent arrive, and [wait] is well past the
  /// delay.
  void tracked(
    String description,
    void Function(void Function() settle, void Function() wait) body,
  ) => test(description, () {
    fakeAsync((async) {
      states = StreamController<td.ConnectionState>();
      network = StreamController<bool>();
      tracker = ConnectionHealthTracker(
        states: states.stream,
        hasNetwork: network.stream,
        after: after,
      );
      seen = [];
      tracker.changes.listen(seen.add);
      body(async.flushMicrotasks, () => async.elapse(after * 2));
      unawaited(tracker.dispose());
      unawaited(states.close());
      unawaited(network.close());
      async.flushMicrotasks();
    });
  });

  tracked('connecting with a network becomes stuck after the delay', (settle, wait) {
    network.add(true);
    states.add(const td.ConnectionStateConnecting());
    settle();
    expect(tracker.health, ConnectionHealth.ok);

    wait();
    expect(tracker.health, ConnectionHealth.stuck);
    expect(seen, [ConnectionHealth.stuck]);
  });

  tracked('ready before the delay stays ok', (settle, wait) {
    states.add(const td.ConnectionStateConnecting());
    settle();
    states.add(const td.ConnectionStateReady());
    wait();
    expect(tracker.health, ConnectionHealth.ok);
    expect(seen, isEmpty);
  });

  tracked('ready or updating clears a stuck connection at once', (settle, wait) {
    states.add(const td.ConnectionStateConnecting());
    wait();
    expect(tracker.health, ConnectionHealth.stuck);

    states.add(const td.ConnectionStateUpdating());
    settle();
    expect(tracker.health, ConnectionHealth.ok);
    expect(seen, [ConnectionHealth.stuck, ConnectionHealth.ok]);
  });

  tracked('connecting to a proxy becomes proxyStuck', (settle, wait) {
    states.add(const td.ConnectionStateConnectingToProxy());
    wait();
    expect(tracker.health, ConnectionHealth.proxyStuck);
  });

  tracked('switching to a proxy starts the clock again', (settle, wait) {
    states.add(const td.ConnectionStateConnecting());
    wait();
    expect(tracker.health, ConnectionHealth.stuck);

    states.add(const td.ConnectionStateConnectingToProxy());
    settle();
    expect(tracker.health, ConnectionHealth.ok);
    wait();
    expect(tracker.health, ConnectionHealth.proxyStuck);
  });

  tracked('waiting for a network is no network, not stuck', (settle, wait) {
    states.add(const td.ConnectionStateWaitingForNetwork());
    wait();
    expect(tracker.health, ConnectionHealth.noNetwork);
    expect(seen, [ConnectionHealth.noNetwork]);
  });

  tracked('losing the network cancels the timer', (settle, wait) {
    network.add(true);
    states.add(const td.ConnectionStateConnecting());
    settle();
    network.add(false);
    wait();
    expect(tracker.health, ConnectionHealth.noNetwork);
    expect(seen, isNot(contains(ConnectionHealth.stuck)));

    // Back on a network, the clock starts over.
    network.add(true);
    settle();
    expect(tracker.health, ConnectionHealth.ok);
    wait();
    expect(tracker.health, ConnectionHealth.stuck);
  });

  test('a request that already timed out has waited long enough', () {
    expect(healthAfterWaiting(const td.ConnectionStateConnecting()), ConnectionHealth.stuck);
    expect(
      healthAfterWaiting(const td.ConnectionStateConnectingToProxy()),
      ConnectionHealth.proxyStuck,
    );
    expect(
      healthAfterWaiting(const td.ConnectionStateWaitingForNetwork()),
      ConnectionHealth.noNetwork,
    );
    expect(healthAfterWaiting(const td.ConnectionStateReady()), ConnectionHealth.ok);
    expect(healthAfterWaiting(null), ConnectionHealth.ok);
  });
}
