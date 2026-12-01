/*
 * SDP extmap alignment for bundled m-lines.
 * Teams builds offers where the same header-extension id maps to different URIs in
 * different bundled sections; Chromium rejects that with
 *   "A BUNDLE group contains a codec collision for header extension id=N".
 * This shim rewrites the local SDP so every bundled section uses one id per URI,
 * then calls the native setLocalDescription. If the rewrite is rejected, it retries
 * once with the untouched original, so the worst case equals unpatched behaviour.
 * Installed at document-start, before Teams' calling stack runs. No loops, no waits.
 */
(() => {
  if (window.__vexaSdpShim) return;
  const Native = window.RTCPeerConnection;
  if (!Native || !Native.prototype || typeof Native.prototype.setLocalDescription !== 'function') return;

  const nativeSet = Native.prototype.setLocalDescription;
  const log = (line) => {
    try { console.log('[SDP] ' + line); } catch (_) { /* logging must never break a join */ }
  };

  function parseSections(lines) {
    const sections = [];
    let current = null;
    for (const line of lines) {
      if (line.startsWith('m=')) {
        current = { id: null, lines: [line] };
        sections.push(current);
      } else if (current) {
        current.lines.push(line);
        const mid = /^a=mid:(\S+)/.exec(line);
        if (mid) current.id = mid[1];
      }
    }
    // BUNDLE ids are a=mid values; fall back to the m-line index when a=mid is absent.
    sections.forEach((section, index) => { if (section.id === null) section.id = String(index); });
    return sections;
  }

  function align(sdp) {
    if (typeof sdp !== 'string' || !sdp.includes('m=')) return sdp;
    const eol = sdp.includes('\r\n') ? '\r\n' : '\n';
    const lines = sdp.split(/\r\n|\n/);
    const firstMedia = lines.findIndex((l) => l.startsWith('m='));
    if (firstMedia < 0) return sdp;

    const bundle = [];
    for (let i = 0; i < firstMedia; i++) {
      const m = /^a=group:BUNDLE\s+(.+)$/.exec(lines[i]);
      if (m) bundle.push(...m[1].trim().split(/\s+/));
    }
    if (!bundle.length) return sdp;

    const sections = parseSections(lines).filter((s) => bundle.includes(s.id));
    if (sections.length < 2) return sdp;

    const extmap = /^a=extmap:(\d+)(?:\/\w+)?\s+(\S+)/;
    const canonical = new Map();
    const used = new Set();
    for (const section of sections) {
      for (const line of section.lines) {
        const m = extmap.exec(line);
        if (!m || canonical.has(m[2])) continue;
        let id = Number(m[1]);
        if (used.has(id)) {
          id = 1;
          while (used.has(id) && id < 256) id++;
        }
        canonical.set(m[2], id);
        used.add(id);
      }
    }

    const changes = [];
    for (const section of sections) {
      section.lines = section.lines.map((line) => {
        const m = extmap.exec(line);
        if (!m) return line;
        const want = canonical.get(m[2]);
        if (want === undefined || want === Number(m[1])) return line;
        changes.push(`m=${section.id} ${m[2]} ${m[1]}->${want}`);
        return line.replace(/^a=extmap:\d+/, `a=extmap:${want}`);
      });
    }
    if (!changes.length) return sdp;

    const rebuilt = [];
    for (let i = 0; i < firstMedia; i++) rebuilt.push(lines[i]);
    // Emit media sections in their original order: rewritten for bundled ones, untouched otherwise.
    let bundledIndex = 0;
    for (const section of parseSections(lines)) {
      if (bundle.includes(section.id)) rebuilt.push(...sections[bundledIndex++].lines);
      else rebuilt.push(...section.lines);
    }
    const out = rebuilt.join(eol);
    log(`aligned ${changes.length} extmap id(s): ${changes.join('; ')}`);
    return out;
  }

  const shim = { align, rewrites: 0, retries: 0 };
  window.__vexaSdpShim = shim;

  Native.prototype.setLocalDescription = function (description) {
    const self = this;
    try {
      if (!description || typeof description.sdp !== 'string') {
        return nativeSet.apply(this, arguments);
      }
      if (!self.__vexaSdpSeq) self.__vexaSdpSeq = ++shim.rewrites;
      const seq = self.__vexaSdpSeq;
      const original = description.sdp;
      if (!self.__vexaSdpLogged) {
        self.__vexaSdpLogged = true;
        const sdpLines = original.split(/\r\n|\n/).filter((l) => l.startsWith('m=') || l.startsWith('a=extmap:') || l.startsWith('a=group:BUNDLE'));
        log(`seq=${seq} type=${description.type} bytes=${original.length} m/extmap lines: ${sdpLines.join(' | ').slice(0, 3000)}`);
      }
      const rewritten = shim.align(original);
      if (rewritten === original) {
        log(`seq=${seq} unchanged`);
        return nativeSet.call(this, { type: description.type, sdp: original });
      }
      let pending;
      try {
        pending = nativeSet.call(this, { type: description.type, sdp: rewritten });
      } catch (error) {
        shim.retries++;
        log(`seq=${seq} retry with original after sync ${error && error.name}`);
        return nativeSet.apply(this, arguments);
      }
      return Promise.resolve(pending).catch((error) => {
        shim.retries++;
        log(`seq=${seq} retry with original after ${error && error.name}: ${error && error.message}`);
        return nativeSet.call(this, { type: description.type, sdp: original });
      });
    } catch (error) {
      return nativeSet.apply(this, arguments);
    }
  };
})();
