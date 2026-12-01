/*
 * CANDIDATE ONLY — page-side connection-health observation for a private Teams test.
 * Not installed in production. It never leaves, stops or removes a bot; it only emits
 * a typed observation when every observed peer connection has been failed/closed for a
 * sustained period, and again when a connection recovers.
 *
 * It reads the peer-connection registry the existing audio hook already keeps
 * (window.__vexa_peer_connections), so it patches nothing and races nothing.
 */
(function () {
  var w = window;
  if (w.__vexaConnectionMonitorInstalled) return;
  w.__vexaConnectionMonitorInstalled = true;

  var THRESHOLD_MS = 10000;
  var POLL_MS = 1000;
  var FAILED = { failed: true, closed: true };
  var LIVE = { connected: true, completed: true };

  function log(message) {
    try {
      (w.logBot || function () {})(message);
    } catch (e) {}
  }

  function statesOf(connections) {
    var states = [];
    for (var i = 0; i < connections.length; i++) {
      try {
        states.push(String(connections[i].iceConnectionState || connections[i].connectionState || 'unknown'));
      } catch (e) {
        states.push('unknown');
      }
    }
    return states;
  }

  /*
   * Pure decision function, mirrored by the Node unit test.
   * Returns { state, failedSince } where state is one of:
   *   idle | checking | connected | unconfirmed
   */
  function evaluate(states, now, failedSince, thresholdMs) {
    if (!states.length) return { state: 'idle', failedSince: null };
    var live = false;
    var allFailed = true;
    for (var i = 0; i < states.length; i++) {
      if (LIVE[states[i]]) live = true;
      if (!FAILED[states[i]]) allFailed = false;
    }
    if (live) return { state: 'connected', failedSince: null };
    if (!allFailed) return { state: 'checking', failedSince: null };
    var since = failedSince === null || failedSince === undefined ? now : failedSince;
    return {
      state: now - since >= thresholdMs ? 'unconfirmed' : 'checking',
      failedSince: since
    };
  }

  var failedSince = null;
  var reported = 'idle';
  var lastStates = [];

  function emit(type, extra) {
    var payload = {
      type: type,
      platform: 'teams',
      peerConnections: lastStates.length,
      iceStates: lastStates,
      action: 'diagnostic only — the bot stays in the meeting'
    };
    if (extra) for (var key in extra) payload[key] = extra[key];
    try {
      (w.logBot || function () {})('[Connection] ' + JSON.stringify(payload));
    } catch (e) {}
    try {
      if (typeof w.__vexaObservation === 'function') {
        w.__vexaObservation('connection', payload, Date.now());
      }
    } catch (e) {}
  }

  function poll() {
    var connections = Array.isArray(w.__vexa_peer_connections) ? w.__vexa_peer_connections : [];
    lastStates = statesOf(connections);
    var previous = failedSince;
    var result = evaluate(lastStates, Date.now(), failedSince, THRESHOLD_MS);
    failedSince = result.failedSince;

    if (result.state === 'unconfirmed' && reported !== 'unconfirmed') {
      reported = 'unconfirmed';
      emit('connection-unconfirmed', {
        failedForMs: previous === null ? 0 : Date.now() - previous
      });
    } else if (result.state === 'connected' && reported === 'unconfirmed') {
      reported = 'connected';
      emit('connection-restored', {});
    } else if (result.state !== 'unconfirmed') {
      reported = result.state;
    }
  }

  w.__vexaConnectionMonitor = { evaluate: evaluate, poll: poll, THRESHOLD_MS: THRESHOLD_MS };
  setInterval(poll, POLL_MS);
  poll();
})();
