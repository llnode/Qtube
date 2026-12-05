(() => {
  const appOrigin = 'https://com.cex.qtube';
  const rolling = globalThis.qtubeRolling === true;
  const audioRelay = globalThis.qtubeAudioRelay === true;
  const clipPath = '/embed/aqz-KE-bpKQ';
  const testPage = 'http://127.0.0.1:39334/qtube-mse-control.html';
  const isEmbed = path => rolling ? /^\/embed\/[A-Za-z0-9_-]{11}$/.test(path) : path === clipPath;
  const isClip = location.origin === 'https://www.youtube.com' && isEmbed(location.pathname) &&
    parent !== window && new URLSearchParams(location.search).get('origin') === appOrigin;
  const params = new URLSearchParams(location.search);
  const firstParty = rolling && parent === window && location.origin === 'https://www.youtube.com' &&
    location.pathname === '/watch' && /^[A-Za-z0-9_-]{11}$/.test(params.get('v') || '') &&
    new URLSearchParams(location.hash.slice(1)).get('qtube-source') === params.get('v');
  const isPlayer = parent === window && (firstParty || location.href === testPage ||
    (location.origin === appOrigin && location.pathname === '/watch-player'));
  if (!isClip && !isPlayer) return;

  const tvMp4Relay = (isClip || firstParty) && new URLSearchParams(location.hash.slice(1)).has('qtube-mp4');
  const webmRelay = firstParty && new URLSearchParams(location.hash.slice(1)).has('qtube-webm');
  const webmPacketLimit = 8 * 1024 * 1024;
  if (firstParty) {
    window.qtubeRequestedVideoHeight = Number(new URLSearchParams(location.hash.slice(1)).get('qtube-height'));
  }
  const fragmentLimit = kind => (webmRelay && kind === 'video' ? 128 :
    (tvMp4Relay || window.qtubeTvMp4Relay ? 32 : 12)) * 1024 * 1024;
  const tracks = { audio: [], video: [] };
  const sizes = { audio: 0, video: 0 };
  let stopped = false;
  let droppedVideoBytes = 0;

  function stopCapture() {
    stopped = true;
    tracks.audio = [];
    tracks.video = [];
  }

  function accept(kind, bytes) {
    if (stopped || (kind !== 'audio' && kind !== 'video') || !(bytes instanceof ArrayBuffer) ||
        bytes.byteLength === 0) return;
    if (bytes.byteLength >= 8 && (ascii(new Uint8Array(bytes), 4) === 'ftyp' ||
        (webmRelay && kind === 'video' && new DataView(bytes).getUint32(0) === 0x1a45dfa3))) {
      tracks[kind] = [];
      sizes[kind] = 0;
    }
    if (sizes[kind] + bytes.byteLength > fragmentLimit(kind)) {
      if (kind === 'video') droppedVideoBytes += bytes.byteLength;
      return;
    }
    tracks[kind].push(new Uint8Array(bytes));
    sizes[kind] += bytes.byteLength;
  }

  function installCapture() {
    const kinds = new WeakMap();
    const source = MediaSource.prototype;
    const sourceBuffer = SourceBuffer.prototype;
    const add = source.addSourceBuffer;
    const append = sourceBuffer.appendBuffer;
    const changeType = sourceBuffer.changeType;
    const videoCodec = tvMp4Relay || webmRelay ? /^video\/mp4;.*(?:avc[13]|vp09|av01)/i : /^video\/mp4;.*avc[13]/i;
    const webmVideo = type => webmRelay && /^video\/webm;.*(?:vp0?9)/i.test(type);
    const kind = type => videoCodec.test(type) || webmVideo(type) ? 'video' :
      /^audio\/mp4;.*mp4a/i.test(type) ? 'audio' : undefined;

    // Keep both test tracks in ISO BMFF. This runs only in the diagnostic clip.
    if (isClip || firstParty) {
      const otherAudio = type => /^audio\/webm/i.test(type) || /^audio\/mp4;[^]*opus/i.test(type);
      const isTypeSupported = MediaSource.isTypeSupported;
      MediaSource.isTypeSupported = function(type) {
        return !otherAudio(type) && isTypeSupported.call(this, type);
      };
      const canPlayType = HTMLMediaElement.prototype.canPlayType;
      HTMLMediaElement.prototype.canPlayType = function(type) {
        return otherAudio(type) ? '' : canPlayType.call(this, type);
      };
    }
    source.addSourceBuffer = function(type) {
      const track = add.call(this, type);
      kinds.set(track, kind(type));
      return track;
    };
    if (changeType) {
      sourceBuffer.changeType = function(type) {
        changeType.call(this, type);
        kinds.set(this, kind(type));
      };
    }
    sourceBuffer.appendBuffer = function(data) {
      append.call(this, data);
      const part = kinds.get(this);
      if ((isClip || firstParty) && rolling && document.getElementById('movie_player')?.classList.contains('ad-showing')) return;
      if (!part || (audioRelay && part !== 'audio') || stopped ||
          data.byteLength === 0 || data.byteLength > fragmentLimit(part)) return;
      const view = ArrayBuffer.isView(data) ? new Uint8Array(data.buffer, data.byteOffset, data.byteLength) :
        new Uint8Array(data);
      const bytes = view.slice().buffer;
      if (isClip) parent.postMessage({ qtubeTestTrack: part, bytes }, appOrigin, [bytes]);
      else accept(part, bytes);
    };
  }

  if (isClip || firstParty || location.href === testPage) {
    installCapture();
    addEventListener('encrypted', () => {
      stopCapture();
      if (isClip) parent.postMessage({ qtubeEncryptedProbe: true }, appOrigin);
    }, true);
  }
  if (!isPlayer) return;
  addEventListener('message', event => {
    const frame = document.querySelector('#player');
    if (event.origin !== 'https://www.youtube.com' || !frame || event.source !== frame.contentWindow ||
        !isEmbed(new URL(frame.src).pathname)) return;
    if (event.data?.qtubeEncryptedProbe) stopCapture();
    if (event.data?.qtubeTestTrack) accept(event.data.qtubeTestTrack, event.data.bytes);
  });

  function ascii(bytes, start) {
    return String.fromCharCode(...bytes.subarray(start, start + 4));
  }
  function view(bytes) {
    return new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  }
  function concat(parts) {
    const result = new Uint8Array(parts.reduce((sum, part) => sum + part.length, 0));
    let offset = 0;
    for (const part of parts) {
      result.set(part, offset);
      offset += part.length;
    }
    return result;
  }
  function box(type, parts) {
    const data = concat([new Uint8Array(8), ...parts]);
    view(data).setUint32(0, data.length);
    for (let n = 0; n < 4; n++) data[4 + n] = type.charCodeAt(n);
    return data;
  }
  function parse(bytes, start = 0, allowPartial = false) {
    const result = [];
    for (let offset = start; offset < bytes.length;) {
      if (bytes.length - offset < 8 && allowPartial) break;
      const size = view(bytes).getUint32(offset);
      if (size < 8) throw Error('Unsupported box size');
      if (offset + size > bytes.length) {
        if (allowPartial) break;
        throw Error('Incomplete box');
      }
      result.push({ type: ascii(bytes, offset + 4), data: bytes.subarray(offset, offset + size) });
      offset += size;
    }
    return result;
  }
  function one(boxes, type) {
    const matches = boxes.filter(item => item.type === type);
    if (matches.length !== 1) throw Error('Expected one ' + type);
    return matches[0].data;
  }
  function children(data) { return parse(data, 8); }
  function setDuration(data, shortOffset, longOffset, ticks) {
    if (!Number.isSafeInteger(ticks) || ticks < 0) throw Error('Invalid media duration');
    if (data[8] === 1) {
      view(data).setBigUint64(longOffset, BigInt(ticks));
    } else {
      if (ticks > 0xffffffff) throw Error('Duration needs a 64-bit box');
      view(data).setUint32(shortOffset, ticks);
    }
  }

  function fragmentDuration(frag, tfhd, trex) {
    const fields = view(tfhd).getUint32(8);
    const defaultDuration = fields & 8 ? view(tfhd).getUint32(16 + (fields & 2 ? 4 : 0)) :
      view(trex).getUint32(20);
    let duration = 0;
    for (const { type, data } of frag) {
      if (type !== 'trun') continue;
      const entries = view(data);
      const flags = entries.getUint32(8);
      const count = entries.getUint32(12);
      if (count > 65536) throw Error('Too many samples in a fragment');
      if (!(flags & 0x100)) {
        duration += count * defaultDuration;
        continue;
      }
      const start = 16 + ((flags & 1) ? 4 : 0) + ((flags & 4) ? 4 : 0);
      const size = 4 + ((flags & 0x200) ? 4 : 0) + ((flags & 0x400) ? 4 : 0) + ((flags & 0x800) ? 4 : 0);
      if (start + count * size > data.length) throw Error('Invalid sample duration table');
      for (let n = 0; n < count; n++) duration += entries.getUint32(start + n * size);
    }
    if (!duration) throw Error('Missing sample duration');
    return duration;
  }

  function setTrackDuration(track, seconds, movieTicks) {
    setDuration(track.clock, 24, 32, Math.ceil(seconds * track.scale));
    setDuration(track.header, 28, 36, movieTicks);
    const edit = children(track.trak).find(item => item.type === 'edts');
    if (edit) {
      const list = one(children(edit.data), 'elst');
      const data = view(list);
      const count = data.getUint32(12);
      const long = list[8] === 1;
      const stride = long ? 20 : 12;
      if (!count || 16 + count * stride > list.length) throw Error('Invalid edit list');
      let remaining = movieTicks;
      for (let n = 0; n < count; n++) {
        const offset = 16 + n * stride;
        const previous = long ? Number(data.getBigUint64(offset)) : data.getUint32(offset);
        const duration = n === count - 1 ? remaining : Math.min(remaining, previous);
        setDuration(list, offset, offset, duration);
        remaining -= duration;
      }
    }
  }

  function readTrack(bytes, id, kind) {
    const stream = parse(bytes, 0, true);
    const init = children(one(stream, 'moov'));
    if (init.some(item => item.type === 'pssh')) throw Error('Encrypted initialization');
    const trak = one(init, 'trak').slice();
    const header = one(children(trak), 'tkhd');
    const idOffset = header[8] === 1 ? 28 : 20;
    const oldId = view(header).getUint32(idOffset);
    view(header).setUint32(idOffset, id);
    const media = children(one(children(trak), 'mdia'));
    const handler = one(media, 'hdlr');
    if (ascii(handler, 16) !== (kind === 'video' ? 'vide' : 'soun')) throw Error('Wrong track type');
    const table = children(one(children(one(media, 'minf')), 'stbl'));
    const stsd = one(table, 'stsd');
    const description = parse(stsd, 16);
    if (!description.length || description.some(entry =>
        !(kind === 'video' ? ['avc1', 'avc3', 'vp09', 'av01'] : ['mp4a']).includes(entry.type))) {
      throw Error('Unsupported sample format');
    }
    const clock = one(media, 'mdhd');
    const scale = view(clock).getUint32(clock[8] === 1 ? 28 : 20);
    if (!scale) throw Error('Missing track time scale');
    const trex = one(children(one(init, 'mvex')), 'trex').slice();
    if (view(trex).getUint32(12) !== oldId) throw Error('Invalid fragment defaults');
    view(trex).setUint32(12, id);
    const parts = [];
    for (let n = 0; n + 1 < stream.length; n++) {
      if (stream[n].type !== 'moof') continue;
      if (stream[n + 1].type !== 'mdat') throw Error('Missing fragment payload');
      const moof = stream[n].data.slice();
      const frag = children(one(children(moof), 'traf'));
      if (frag.some(item => ['senc', 'saiz', 'saio'].includes(item.type))) throw Error('Encrypted media fragment');
      const head = one(frag, 'tfhd');
      if ((view(head).getUint32(8) & 1) !== 0 || view(head).getUint32(12) !== oldId ||
          !frag.some(item => item.type === 'trun' && (view(item.data).getUint32(8) & 1) !== 0)) {
        throw Error('Unsupported sample offsets');
      }
      view(head).setUint32(12, id);
      const tfdt = one(frag, 'tfdt');
      const time = tfdt[8] === 1 ? Number(view(tfdt).getBigUint64(12)) : view(tfdt).getUint32(12);
      if (!Number.isSafeInteger(time)) throw Error('Invalid fragment timestamp');
      const at = time / scale;
      if (!rolling && parts.length && parts[parts.length - 1].at >= at) throw Error('Discontinuous fragment timestamps');
      const end = (time + fragmentDuration(frag, head, trex)) / scale;
      parts.push({ at, end, moof, mdat: stream[n + 1].data,
        offset: stream[n].data.byteOffset - bytes.byteOffset });
      n++;
    }
    if (rolling) parts.sort((left, right) => left.at - right.at);
    const ordered = rolling ? parts.filter((part, index) => !index || part.at !== parts[index - 1].at) : parts;
    return { stream, init, trak, trex, parts: ordered, clock, header, scale, bytes, stsd };
  }

  function ebmlVint(bytes, offset, keepMarker = false) {
    const first = bytes[offset];
    if (!first) return;
    let marker = 128;
    let size = 1;
    while (!(marker & first)) { marker >>= 1; size++; }
    if (offset + size > bytes.length) return;
    let value = keepMarker ? first : first & (marker - 1);
    let unknown = !keepMarker && value === marker - 1;
    for (let index = 1; index < size; index++) {
      const byte = bytes[offset + index];
      value = value * 256 + byte;
      unknown &&= byte === 255;
    }
    if (unknown) return { size, value: -1 };
    if (Number.isSafeInteger(value)) return { size, value };
  }

  function ebmlElements(bytes, start, end, root = false, rollingClusters = false) {
    const elements = [];
    for (let offset = start; offset < end;) {
      const id = ebmlVint(bytes, offset, true);
      const size = id && ebmlVint(bytes, offset + id.size);
      if (!size) break;
      const body = offset + id.size + size.size;
      let tail = root && id.value === 0x18538067 ? end : body + size.value;
      let partial = false;
      // An MSE WebM cluster can run to the next segment-level element.
      if (rollingClusters && id.value === 0x1f43b675 && size.value < 0) {
        tail = body;
        for (; tail < end;) {
          const child = ebmlVint(bytes, tail, true);
          if (!child || [0x1f43b675, 0x1549a966, 0x1654ae6b, 0x1c53bb6b].includes(child.value)) break;
          const length = ebmlVint(bytes, tail + child.size);
          if (!length || length.value < 0) break;
          const childEnd = tail + child.size + length.size + length.value;
          if (childEnd > end) break;
          tail = childEnd;
        }
        const next = ebmlVint(bytes, tail, true)?.value;
        partial = ![0x1f43b675, 0x1549a966, 0x1654ae6b, 0x1c53bb6b].includes(next);
      } else if (rollingClusters && id.value === 0x1f43b675 && tail > end) {
        tail = end;
        partial = true;
      }
      if (tail > end || tail < body) break;
      elements.push({ id: id.value, start: offset, body, end: tail, partial });
      if (partial) break;
      offset = tail;
    }
    return elements;
  }

  function ebmlNumber(bytes, element, fallback = 0) {
    if (!element || element.end - element.body > 6) return fallback;
    let number = 0;
    for (let offset = element.body; offset < element.end; offset++) number = number * 256 + bytes[offset];
    return number;
  }

  function vp9Mp4Track(width, height, color) {
    const fields = new Uint8Array(84);
    const tk = view(fields);
    tk.setUint32(0, 7);
    tk.setUint32(12, 1);
    tk.setUint32(40, 0x10000);
    tk.setUint32(56, 0x10000);
    tk.setUint32(72, 0x40000000);
    tk.setUint32(76, width * 65536);
    tk.setUint32(80, height * 65536);
    const header = box('tkhd', [fields]);
    const times = new Uint8Array(24);
    view(times).setUint32(12, 1000);
    view(times).setUint16(20, 0x55c4);
    const clock = box('mdhd', [times]);
    const handler = new Uint8Array(25);
    handler.set([118, 105, 100, 101], 8);
    const sample = new Uint8Array(78);
    const visual = view(sample);
    visual.setUint16(6, 1);
    visual.setUint16(24, width);
    visual.setUint16(26, height);
    visual.setUint32(28, 0x480000);
    visual.setUint32(32, 0x480000);
    visual.setUint16(40, 1);
    visual.setUint16(74, 24);
    visual.setUint16(76, 0xffff);
    const vpcc = box('vpcC', [new Uint8Array([1, 0, 0, 0, color.depth > 8 ? 2 : 0,
      Math.max(width, height) > 4096 ? 61 : 51, (color.depth << 4) | 2 | color.full,
      color.primaries, color.transfer, color.matrix, 0, 0])]);
    const colr = new Uint8Array([110, 99, 108, 120, 0, color.primaries, 0, color.transfer, 0, color.matrix, color.full << 7]);
    const oneEntry = new Uint8Array([0, 0, 0, 0, 0, 0, 0, 1]);
    const empty = new Uint8Array(8);
    const stsd = box('stsd', [oneEntry, box('vp09', [sample, vpcc, box('colr', [colr])])]);
    const stbl = box('stbl', [stsd,
      box('stts', [empty]), box('stsc', [empty]), box('stsz', [new Uint8Array(12)]), box('stco', [empty])]);
    const dref = box('dref', [oneEntry, box('url ', [new Uint8Array([0, 0, 0, 1])])]);
    const vmhd = new Uint8Array(12);
    vmhd[3] = 1;
    const minf = box('minf', [box('vmhd', [vmhd]), box('dinf', [dref]), stbl]);
    const defaults = new Uint8Array(24);
    view(defaults).setUint32(4, 1);
    view(defaults).setUint32(8, 1);
    const trak = box('trak', [header, box('mdia', [clock, box('hdlr', [handler]), minf])]);
    const tkhd = one(children(trak), 'tkhd');
    const mdhd = one(children(one(children(trak), 'mdia')), 'mdhd');
    return { trak, header: tkhd, clock: mdhd, trex: box('trex', [defaults]), scale: 1000, stsd };
  }

  function vp9Mp4Fragment(samples, end, offset) {
    const tfhd = box('tfhd', [new Uint8Array([0, 2, 0, 0, 0, 0, 0, 1])]);
    const decodeTime = new Uint8Array(12);
    decodeTime[0] = 1;
    view(decodeTime).setBigUint64(4, BigInt(samples[0].time));
    const run = new Uint8Array(12 + 12 * samples.length);
    const table = view(run);
    table.setUint32(0, 0x701);
    table.setUint32(4, samples.length);
    let cursor = 12;
    for (let index = 0; index < samples.length; index++) {
      const sample = samples[index];
      const next = samples[index + 1]?.time ?? end;
      if (next <= sample.time) throw Error('Unordered WebM video samples');
      table.setUint32(cursor, next - sample.time);
      table.setUint32(cursor + 4, sample.bytes.length);
      table.setUint32(cursor + 8, sample.key ? 0x02000000 : 0x01010000);
      cursor += 12;
    }
    const moof = box('moof', [box('mfhd', [new Uint8Array(8)]),
      box('traf', [tfhd, box('tfdt', [decodeTime]), box('trun', [run])])]);
    view(one(children(one(children(moof), 'traf')), 'trun')).setUint32(16, moof.length + 8);
    return { at: samples[0].time / 1000, end: end / 1000, moof,
      mdat: box('mdat', samples.map(sample => sample.bytes)), offset, randomAccess: samples[0].key };
  }

  function readWebmVideo(bytes, audio) {
    const childrenOf = element => element ? ebmlElements(bytes, element.body, element.end) : [];
    const segment = ebmlElements(bytes, 0, bytes.length, true).find(element => element.id === 0x18538067);
    const elements = segment ? ebmlElements(bytes, segment.body, segment.end, false, true) : [];
    const info = childrenOf(elements.find(element => element.id === 0x1549a966));
    const scale = ebmlNumber(bytes, info.find(element => element.id === 0x2ad7b1), 1000000) / 1000000;
    const entries = childrenOf(elements.find(element => element.id === 0x1654ae6b)).filter(element => element.id === 0xae);
    if (entries.length !== 1) throw Error('Expected one WebM video track');
    const track = childrenOf(entries[0]);
    const codec = track.find(element => element.id === 0x86);
    if (!codec || codec.end - codec.body !== 5 || String.fromCharCode(...bytes.subarray(codec.body, codec.end)) !== 'V_VP9' ||
        track.some(element => element.id === 0x6d80)) throw Error('Unsupported or encrypted WebM track');
    const number = ebmlNumber(bytes, track.find(element => element.id === 0xd7));
    const defaultDuration = ebmlNumber(bytes, track.find(element => element.id === 0x23e383)) / 1000000;
    const video = childrenOf(track.find(element => element.id === 0xe0));
    const width = ebmlNumber(bytes, video.find(element => element.id === 0xb0));
    const height = ebmlNumber(bytes, video.find(element => element.id === 0xba));
    if (!number || !width || !height || width > 16384 || height > 16384 || !(scale > 0)) throw Error('Invalid WebM video track');
    const colours = childrenOf(video.find(element => element.id === 0x55b0));
    const colour = (id, fallback) => ebmlNumber(bytes, colours.find(element => element.id === id), fallback);
    const state = vp9Mp4Track(width, height, { depth: colour(0x55b2, 8), matrix: colour(0x55b1, 2),
      transfer: colour(0x55ba, 2), primaries: colour(0x55bb, 2), full: Number(colour(0x55b9, 1) === 2) });
    const clusters = elements.filter(element => element.id === 0x1f43b675);
    const groups = [];
    for (const cluster of clusters) {
      const list = childrenOf(cluster);
      const start = ebmlNumber(bytes, list.find(element => element.id === 0xe7));
      const samples = [];
      for (const element of list) {
        const fields = element.id === 0xa0 ? childrenOf(element) : [];
        const block = element.id === 0xa3 ? element : fields.find(field => field.id === 0xa1);
        if (!block) continue;
        const trackNumber = ebmlVint(bytes, block.body);
        if (!trackNumber || trackNumber.value !== number) continue;
        const timeOffset = block.body + trackNumber.size;
        if (timeOffset + 3 >= block.end || bytes[timeOffset + 2] & 6) throw Error('Unsupported WebM video block');
        const flags = bytes[timeOffset + 2];
        const time = Math.round((start + view(bytes).getInt16(timeOffset)) * scale);
        const key = element.id === 0xa3 ? Boolean(flags & 0x80) : !fields.some(field => field.id === 0xfb);
        samples.push({ time, key, offset: element.start, bytes: bytes.subarray(timeOffset + 3, block.end) });
      }
      if (samples.length) groups.push({ samples, offset: cluster.start, partial: cluster.partial });
    }
    const parts = [];
    for (let index = 0; index < groups.length; index++) {
      const group = groups[index];
      const samples = group.samples;
      const last = samples[samples.length - 1].time;
      const next = groups[index + 1]?.samples[0].time;
      const estimate = Math.max(1, Math.round(defaultDuration || last - (samples[samples.length - 2]?.time ?? last - 16)));
      const end = next > last && next - last <= 200 ? next : last + estimate;
      let chunkStart = 0;
      let chunkBytes = 0;
      for (let sampleIndex = 0; sampleIndex < samples.length; sampleIndex++) {
        const sample = samples[sampleIndex];
        if (chunkBytes && chunkBytes + sample.bytes.length > webmPacketLimit) {
          parts.push(vp9Mp4Fragment(samples.slice(chunkStart, sampleIndex), sample.time, group.offset));
          chunkBytes = 0;
          chunkStart = sampleIndex;
        }
        chunkBytes += sample.bytes.length;
      }
      if (!group.partial) {
        parts.push(vp9Mp4Fragment(samples.slice(chunkStart), end, group.offset));
      }
    }
    const lastCluster = clusters[clusters.length - 1];
    const lastGroup = groups[groups.length - 1];
    return { ...state, webm: true, bytes, parts, init: audio.init, stream: audio.stream,
      initEnd: clusters[0]?.start ?? (elements[elements.length - 1]?.end ?? bytes.length),
      parsedEnd: lastCluster?.partial ? lastCluster.start : lastCluster?.end,
      trailingCluster: lastCluster?.partial && lastGroup?.offset === lastCluster.start ? lastCluster : undefined,
      trailingSamples: lastGroup?.samples };
  }

  window.qtubeFragmentProbe = {
    state() { return { audioBytes: sizes.audio, videoBytes: sizes.video, stopped, error: this.error || '' }; },
    prepare() {
      if (this.output) return this.output.length;
      if (stopped || !sizes.audio || !sizes.video) return 0;
      try {
        const video = readTrack(concat(tracks.video), 1, 'video');
        const audio = readTrack(concat(tracks.audio), 2, 'audio');
        if (!video.parts.length || !audio.parts.length) return 0;
        const end = Math.min(video.parts[video.parts.length - 1].end, audio.parts[audio.parts.length - 1].end);
        if (end < 20 || video.parts[0].at > 1 || audio.parts[0].at > 1) return 0;
        const mvhd = one(video.init, 'mvhd').slice();
        const movieScale = view(mvhd).getUint32(mvhd[8] === 1 ? 28 : 20);
        if (!movieScale) throw Error('Missing movie time scale');
        const ticks = Math.ceil(end * movieScale);
        setDuration(mvhd, 24, 32, ticks);
        setTrackDuration(video, end, ticks);
        setTrackDuration(audio, end, ticks);
        view(mvhd).setUint32(mvhd.length - 4, 3);
        const duration = new Uint8Array(8);
        view(duration).setUint32(4, ticks);
        const mvex = box('mvex', [box('mehd', [duration]), video.trex, audio.trex]);
        const moov = box('moov', [mvhd, video.trak, audio.trak, mvex]);
        const fragments = [...video.parts, ...audio.parts].filter(part => part.at < end).sort((a, b) => a.at - b.at);
        const result = [one(video.stream, 'ftyp'), moov];
        fragments.forEach((part, index) => {
          view(one(children(part.moof), 'mfhd')).setUint32(12, index + 1);
          result.push(part.moof, part.mdat);
        });
        this.output = concat(result);
        stopCapture();
        this.error = '';
        return this.output.length;
      } catch (error) {
        this.error = String(error.message);
        return 0;
      }
    },
    read(offset, length) { return this.output?.slice(offset, offset + length).buffer; }
  };
  if (!rolling) return;
  let sequence = 0;
  let moofSequence = 1;
  let videoEnd = 0;
  let audioEnd = 0;
  let lastDemand = 0;
  let lastDemandAt = 0;
  let initial = true;
  let videoInitSig = '';
  let audioInitSig = '';
  let packet;
  let done = false;
  let audioStats;
  let audioSegments = 0;
  let qualitySeekAt = 0;
  let initialOverlapWaitAt = 0;
  let qualityWait = '';
  let captureTiming = '';

  function trackSignature(track) {
    return track.scale + ':' + Array.from(track.stsd).join(',');
  }

  function buildCombinedInit(video, audio) {
    const mvhd = one(video.init, 'mvhd').slice();
    setDuration(mvhd, 24, 32, 0);
    view(mvhd).setUint32(mvhd.length - 4, 3);
    const traks = [video, audio].map(track => {
      const trakCopy = track.trak.slice();
      const headerCopy = one(children(trakCopy), 'tkhd');
      const clockCopy = one(children(one(children(trakCopy), 'mdia')), 'mdhd');
      setDuration(headerCopy, 28, 36, 0);
      setDuration(clockCopy, 24, 32, 0);
      return box('trak', children(trakCopy).filter(item => item.type !== 'edts').map(item => item.data));
    });
    return concat([one(video.stream, 'ftyp'),
      box('moov', [mvhd, traks[0], traks[1], box('mvex', [video.trex, audio.trex])])]);
  }

  function trimWebmCluster(track, previousEnd) {
    const cluster = track.trailingCluster;
    if (!cluster) return;
    const keep = track.trailingSamples.find(sample => sample.time / 1000 >= previousEnd - 0.001)?.offset;
    const first = track.trailingSamples[0].offset;
    if (keep === undefined || keep <= first) return;
    const header = track.bytes.slice(cluster.start, first);
    const id = ebmlVint(header, 0, true);
    const size = ebmlVint(header, id.size);
    if (size.value >= 0) {
      let remaining = size.value - (keep - first);
      for (let index = id.size + size.size - 1; index >= id.size; index--) {
        header[index] = remaining % 256;
        remaining = Math.floor(remaining / 256);
      }
      header[id.size] |= 1 << (8 - size.size);
    }
    return [header, track.bytes.subarray(keep)];
  }

  if (audioRelay) {
    addEventListener('message', event => {
      const frame = document.querySelector('#player');
      if (frame && event.source === frame.contentWindow && event.origin === 'https://www.youtube.com' &&
          event.data?.qtubeAudioOnlyStats) audioStats = event.data.qtubeAudioOnlyStats;
    });
  }

  function trimTrack(track, kind, previousEnd) {
    const remaining = track.parts.filter(part => part.end > previousEnd + 0.001);
    const next = remaining.reduce((offset, part) => Math.min(offset, part.offset), Infinity);
    if (track.webm) {
      const offset = Number.isFinite(next) ? next : track.parsedEnd ?? track.initEnd;
      const trimmed = offset === track.trailingCluster?.start ? trimWebmCluster(track, previousEnd) : undefined;
      const keep = [track.bytes.subarray(0, track.initEnd),
        ...(trimmed ?? [track.bytes.subarray(offset)]),
        ...tracks[kind].slice(track.chunkCount)];
      tracks[kind] = keep;
      sizes[kind] = keep.reduce((total, bytes) => total + bytes.length, 0);
      return;
    }
    const movie = one(track.stream, 'moov');
    const last = track.stream[track.stream.length - 1];
    const unprocessed = last.data.byteOffset - track.bytes.byteOffset + (last.type === 'moof' ? 0 : last.data.length);
    const offset = Number.isFinite(next) ? next : unprocessed;
    const keep = [one(track.stream, 'ftyp'), movie, track.bytes.subarray(offset),
      ...tracks[kind].slice(track.chunkCount)];
    tracks[kind] = keep;
    sizes[kind] = keep.reduce((total, bytes) => total + bytes.length, 0);
  }

  function makeAudioPacket(duration) {
    const audio = readTrack(concat(tracks.audio), 2, 'audio');
    audio.chunkCount = tracks.audio.length;
    if (initial) {
      if (!audio.parts.length) return;
      audioEnd = audio.parts[0].at;
      const mvhd = one(audio.init, 'mvhd').slice();
      setDuration(mvhd, 24, 32, 0);
      view(mvhd).setUint32(mvhd.length - 4, 3);
      setDuration(audio.header, 28, 36, 0);
      setDuration(audio.clock, 24, 32, 0);
      const trak = box('trak', children(audio.trak).filter(item => item.type !== 'edts').map(item => item.data));
      packet = { init: true, seconds: 0, end: false, timelineStart: audioEnd, bytes: concat([one(audio.stream, 'ftyp'),
        box('moov', [mvhd, trak, box('mvex', [audio.trex])])]) };
      return;
    }
    const parts = audio.parts.filter(part => part.at >= audioEnd - 0.045 && part.end > audioEnd + 0.02);
    const first = parts[0];
    if (!first || first.at > audioEnd + 0.18 || first.end - audioEnd > 20) return;
    view(one(children(first.moof), 'mfhd')).setUint32(12, moofSequence++);
    packet = {init:false, seconds:first.end - audioEnd, end:first.end >= duration - 0.25,
      bytes:concat([first.moof, first.mdat]), cut:first.end, audioCursor:first.end, audio };
  }

  function makePacket(duration) {
    if (packet || stopped || done || !sizes.audio) return;
    if (audioRelay) {
      makeAudioPacket(duration);
      return;
    }
    if (!sizes.video) return;
    const endTolerance = webmRelay ? 0.08 : 0.65;
    if (!initial && duration > 0 && videoEnd >= duration - endTolerance && audioEnd >= duration - endTolerance) {
      // IFrame duration may be rounded upward relative to both encoded tracks.
      packet = { finish:true, init:false, seconds:0, end:true, bytes:new Uint8Array(0) };
      return;
    }
    const audio = readTrack(concat(tracks.audio), 2, 'audio');
    const videoBytes = concat(tracks.video);
    const video = webmRelay && videoBytes.length >= 4 && view(videoBytes).getUint32(0) === 0x1a45dfa3 ?
      readWebmVideo(videoBytes, audio) : readTrack(videoBytes, 1, 'video');
    if (webmRelay) {
      captureTiming = (video.webm ? 'webm' : 'mp4') + ' ' +
        (video.parts[0]?.at ?? '-') + '/' + (video.parts[video.parts.length - 1]?.end ?? '-') + ' ' +
        (audio.parts[0]?.at ?? '-') + '/' + (audio.parts[audio.parts.length - 1]?.end ?? '-');
    }
    // The embed can append a low-resolution startup representation before the
    // quality request takes effect. Publish only the requested representation.
    const requestedHeight = window.qtubeLiveRelay ? 0 : window.qtubeRequestedVideoHeight;
    if (requestedHeight > 0) {
      const header = view(video.header);
      const width = header.getUint32(header.byteLength - 8) / 65536;
      const height = header.getUint32(header.byteLength - 4) / 65536;
      const shortSide = Math.min(width, height);
      const longSide = Math.max(width, height);
      const nominalHeight = Math.max(shortSide, longSide * 9 / 16);
      const quality = [4320, 2160, 1440, 1080, 720, 480, 360, 240, 144]
        .find(level => nominalHeight >= level * 0.96);
      if (quality !== requestedHeight) {
        qualityWait = 'capture=' + (quality || 0);
        return;
      }
    }
    video.chunkCount = tracks.video.length;
    audio.chunkCount = tracks.audio.length;
    if (initial) {
      if (!video.parts.length || !audio.parts.length) return;
      const target = window.qtubeRequestedVideoStart;
      if (requestedHeight > 0 && target >= 0 &&
          (video.parts[0].at > target + 0.35 || audio.parts[0].at > target + 0.35)) {
        if (Date.now() - qualitySeekAt >= 6000) {
          qualitySeekAt = Date.now();
          window.qtubeSeekSourceForQuality?.(Math.max(0, target - 12));
        }
        qualityWait = 'capture begins at ' + Math.round(video.parts[0].at) + '/' + Math.round(audio.parts[0].at);
        return;
      }
      qualityWait = '';
      const now = Date.now();
      const waitedMs = initialOverlapWaitAt ? now - initialOverlapWaitAt : 0;
      const strictLead = (!window.qtubeLiveRelay && !(target > 1) && video.parts[0].at <= 0.35) ? 0.5 : 0.35;
      const maxLead = waitedMs >= 2500 ? 2.0 : strictLead;
      const findCoveringAudio = part => audio.parts.find(audioPart =>
        audioPart.at <= part.at + maxLead && audioPart.end > part.at + 0.04);
      const videoCandidates = webmRelay ? video.parts.filter(part => part.randomAccess !== false) : video.parts;
      const firstVideo = videoCandidates.find(part => !!findCoveringAudio(part));
      if (!firstVideo) {
        if (!initialOverlapWaitAt) initialOverlapWaitAt = now;
        qualityWait = 'waiting for overlapping tracks';
        return;
      }
      if (!window.qtubeLiveRelay && !(target > 1) && video.parts[0].at <= 0.35 && firstVideo.at > 0.5 && waitedMs < 2500) {
        if (!initialOverlapWaitAt) initialOverlapWaitAt = now;
        qualityWait = 'waiting for initial audio at 0';
        return;
      }
      const firstAudio = findCoveringAudio(firstVideo);
      if (!firstAudio) {
        if (!initialOverlapWaitAt) initialOverlapWaitAt = now;
        qualityWait = 'waiting for overlapping audio';
        return;
      }
      initialOverlapWaitAt = 0;
      videoEnd = firstVideo.at;
      audioEnd = firstAudio.at;
      if (window.qtubeFileDownload && (videoEnd > 0.3 || audioEnd > 0.3)) return;
      packet = { init: true, discontinuity: false, seconds: 0, end: false, timelineStart: videoEnd,
        bytes: buildCombinedInit(video, audio),
        videoInitSig: trackSignature(video), audioInitSig: trackSignature(audio) };
      return;
    }

    const nextVideo = video.parts.filter(part => part.at >= videoEnd - 0.035 && part.end > videoEnd + 0.02);
    const nextAudio = audio.parts.filter(part => part.at >= audioEnd - 0.045 && part.end > audioEnd + 0.02);
    if (!nextVideo.length || nextVideo[0].at > videoEnd + 0.14) {
      if (webmRelay) qualityWait = 'waiting for contiguous video at ' + videoEnd;
      return;
    }
    const audioAvailable = Math.max(audioEnd, nextAudio[nextAudio.length - 1]?.end ?? 0);
    const videoGroup = [];
    let videoPayload = 0;
    const targetSpan = sequence === 0 ? 1.5 : 4;
    for (const part of nextVideo) {
      if (videoGroup.length && part.end - nextVideo[0].at > 8) break;
      if (part.end - nextVideo[0].at > 19 || part.end > audioAvailable + 0.2) break;
      if (videoGroup.length && part.at > videoGroup[videoGroup.length - 1].end + 0.14) break;
      const partSize = part.moof.length + part.mdat.length;
      if (webmRelay && videoGroup.length && videoPayload + partSize > webmPacketLimit) break;
      videoGroup.push(part);
      videoPayload += partSize;
      if (part.end - nextVideo[0].at >= targetSpan) break;
    }
    if (!videoGroup.length) {
      if (webmRelay) qualityWait = 'waiting for audio through ' + nextVideo[0].end;
      return;
    }
    const cut = videoGroup[videoGroup.length - 1].end;
    const audioGroup = [];
    let audioCursor = audioEnd;
    for (const part of nextAudio) {
      if (part.at >= cut || part.at > audioCursor + 0.14) break;
      audioGroup.push(part);
      audioCursor = part.end;
    }
    if (audioCursor + 0.2 < cut) {
      if (webmRelay) qualityWait = 'waiting for contiguous audio at ' + audioCursor;
      return;
    }
    if (sequence === 0 && audioGroup.length === 0) {
      qualityWait = 'waiting for initial audio coverage';
      return;
    }
    qualityWait = '';
    const nextVideoSig = trackSignature(video);
    const nextAudioSig = trackSignature(audio);
    if (!window.qtubeFileDownload && (nextVideoSig !== videoInitSig || nextAudioSig !== audioInitSig)) {
      // YouTube switched representation (resolution/codec/SPS-PPS). Emit an HLS discontinuity + new init map
      // before sending fragments from the new stream so the decoder reconfigures cleanly without corrupt frames.
      packet = { init: true, discontinuity: true, seconds: 0, end: false, timelineStart: videoEnd,
        bytes: buildCombinedInit(video, audio), videoInitSig: nextVideoSig, audioInitSig: nextAudioSig };
      return;
    }
    const ordered = [...videoGroup, ...audioGroup].sort((a, b) => a.at - b.at);
    const bytes = [];
    for (const part of ordered) {
      view(one(children(part.moof), 'mfhd')).setUint32(12, moofSequence++);
      bytes.push(part.moof, part.mdat);
    }
    const finished = Number.isFinite(duration) && duration > 0 && cut >= duration - (webmRelay ? endTolerance : 0.3);
    packet = {init:false, seconds:cut - videoEnd, end:finished, bytes:concat(bytes),
      cut, audioCursor, video, audio, videoGap:videoGroup[0].at - videoEnd,
      audioGap:audioGroup.length ? audioGroup[0].at - audioEnd : 0 };
  }

  window.qtubeRollingProbe = {
    restart(seconds) {
      if (stopped) return;
      // Keep the initialization boxes and the data collected around the resumed playhead.
      for (const kind of ['video', 'audio']) {
        if (!sizes[kind]) continue;
        try {
          const track = readTrack(concat(tracks[kind]), kind === 'video' ? 1 : 2, kind);
          track.chunkCount = tracks[kind].length;
          trimTrack(track, kind, Math.max(0, seconds - 3));
        } catch (_) {
          // A new initialization segment can still arrive from the embed.
        }
      }
      initial = true;
      initialOverlapWaitAt = 0;
      videoInitSig = '';
      audioInitSig = '';
      done = false;
      packet = undefined;
      lastDemand = 0;
      lastDemandAt = 0;
    },
    state() { return { videoEnd, audioEnd, lastDemand, sequence, done, audioStats, audioSegments, qualityWait, captureTiming,
      packetBytes: packet?.bytes.length ?? 0, audioBytes: sizes.audio, videoBytes: sizes.video, droppedVideoBytes,
      error: this.error || '' }; },
    next(duration) {
      try {
        makePacket(duration);
        this.error = '';
        return packet ? [packet.bytes.length, packet.seconds, packet.init, packet.end,
          !packet.init && !packet.finish && !packet.video, packet.timelineStart || 0,
          packet.videoGap || 0, packet.audioGap || 0, Boolean(packet.discontinuity)] : [];
      } catch (error) {
        this.error = String(error.message);
        return [];
      }
    },
    read(offset, length) { return packet?.bytes.slice(offset, offset + length).buffer; },
    commit() {
      if (!packet) return;
      if (packet.finish) {
        done = true;
      } else if (packet.init) {
        initial = false;
        if (packet.videoInitSig) videoInitSig = packet.videoInitSig;
        if (packet.audioInitSig) audioInitSig = packet.audioInitSig;
      } else {
        videoEnd = packet.cut;
        audioEnd = packet.audioCursor;
        if (packet.video) trimTrack(packet.video, 'video', videoEnd);
        else audioSegments++;
        trimTrack(packet.audio, 'audio', audioEnd);
        sequence++;
        done = packet.end;
      }
      packet = undefined;
    },
    requestMore(nativeTime, duration) {
      const backgroundAudio = audioRelay && document.hidden;
      const lead = audioRelay && !backgroundAudio ? 13 : 60;
      const bufferedEnd = backgroundAudio ? Math.max(videoEnd, audioEnd) : videoEnd;
      if (stopped || done || bufferedEnd - nativeTime > lead || !duration || bufferedEnd >= duration - 0.12) return;
      if (Date.now() - lastDemandAt < (lastDemand === bufferedEnd ? 6900 : 2500)) return;
      lastDemand = bufferedEnd;
      lastDemandAt = Date.now();
      const target = Math.min(duration - 0.12, bufferedEnd + 0.16);
      if (backgroundAudio) {
        document.querySelector('#player')?.contentWindow?.postMessage(
          { qtubeAudioOnly:true, targetMs:Math.round(target * 1000), nearEnd:duration - bufferedEnd < 25 }, 'https://www.youtube.com');
      }
      window.qtubeRequestMore?.(target, !audioRelay && bufferedEnd - nativeTime <= 18);
    }
  };

})();
