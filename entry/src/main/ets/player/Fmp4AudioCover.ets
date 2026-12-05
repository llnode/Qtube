export interface TrackInitInfo {
  videoTrackId: number;
  videoScale: number;
  audioTrackId: number;
  audioScale: number;
  audioDefaultDuration: number;
  audioDefaultSize: number;
  audioDefaultFlags: number;
  audioSignature: string;
}

export interface PreviousSegmentData {
  bytes: Uint8Array;
  info: TrackInitInfo;
}

export interface AudioCoverResult {
  bytes: Uint8Array;
  covered: boolean;
  addedFragments: number;
  audioStart: number;
  videoStart: number;
}

interface BoxSlice {
  type: string;
  start: number;
  end: number;
  data: Uint8Array;
}

interface ParsedMoof {
  moof: Uint8Array;
  mdat: Uint8Array;
  trackId: number;
  baseTicks: number;
  at: number;
  end: number;
  tfhd: Uint8Array;
  truns: Uint8Array[];
}

interface ParsedSample {
  timeTicks: number;
  duration: number;
  size: number;
  flags: number;
  cto: number;
  mdatOffset: number;
}

interface ParsedSampleRun {
  samples: ParsedSample[];
  hasFlags: boolean;
  hasCto: boolean;
  trunVersion: number;
}

interface TfhdDefaults {
  trackId: number;
  flags: number;
  hasBaseDataOffset: boolean;
  defaultDuration: number;
  defaultSize: number;
  defaultFlags: number;
}

interface BuiltFragment {
  at: number;
  end: number;
  baseTicks: number;
  moof: Uint8Array;
  mdat: Uint8Array;
}

function readAscii(bytes: Uint8Array, offset: number): string {
  return String.fromCharCode(bytes[offset], bytes[offset + 1], bytes[offset + 2], bytes[offset + 3]);
}

function readUint64Safe(view: DataView, offset: number): number {
  const high = view.getUint32(offset);
  const low = view.getUint32(offset + 4);
  const value = high * 4294967296 + low;
  return Number.isSafeInteger(value) ? value : -1;
}

function writeUint64Safe(view: DataView, offset: number, value: number): void {
  const high = Math.floor(value / 4294967296);
  const low = value - high * 4294967296;
  view.setUint32(offset, high >>> 0);
  view.setUint32(offset + 4, low >>> 0);
}

function parseBoxes(bytes: Uint8Array, start: number = 0, end: number = bytes.length): BoxSlice[] {
  const result: BoxSlice[] = [];
  const dv = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  let offset = start;
  while (offset + 8 <= end) {
    let size = dv.getUint32(offset);
    const type = readAscii(bytes, offset + 4);
    let headerSize = 8;
    if (size === 1) {
      if (offset + 16 > end) {
        break;
      }
      size = readUint64Safe(dv, offset + 8);
      headerSize = 16;
    } else if (size === 0) {
      size = end - offset;
    }
    if (size < headerSize || offset + size > end) {
      break;
    }
    result.push({
      type,
      start: offset,
      end: offset + size,
      data: bytes.subarray(offset, offset + size)
    });
    offset += size;
  }
  return result;
}

function childBoxes(box: Uint8Array, headerOffset: number = 8): BoxSlice[] {
  return parseBoxes(box, headerOffset, box.length);
}

function findBox(boxes: BoxSlice[], type: string): Uint8Array | undefined {
  for (let i = 0; i < boxes.length; i++) {
    if (boxes[i].type === type) {
      return boxes[i].data;
    }
  }
  return undefined;
}

function concatBytes(parts: Uint8Array[]): Uint8Array {
  let total = 0;
  for (let i = 0; i < parts.length; i++) {
    total += parts[i].length;
  }
  const out = new Uint8Array(total);
  let offset = 0;
  for (let i = 0; i < parts.length; i++) {
    out.set(parts[i], offset);
    offset += parts[i].length;
  }
  return out;
}

function makeBox(type: string, payloads: Uint8Array[]): Uint8Array {
  let bodyLen = 0;
  for (let i = 0; i < payloads.length; i++) {
    bodyLen += payloads[i].length;
  }
  const out = new Uint8Array(8 + bodyLen);
  const dv = new DataView(out.buffer);
  dv.setUint32(0, out.length);
  for (let i = 0; i < 4; i++) {
    out[4 + i] = type.charCodeAt(i);
  }
  let offset = 8;
  for (let i = 0; i < payloads.length; i++) {
    out.set(payloads[i], offset);
    offset += payloads[i].length;
  }
  return out;
}

function bytesSignature(bytes: Uint8Array): string {
  const parts: string[] = [];
  for (let i = 0; i < bytes.length; i++) {
    parts.push(bytes[i].toString(16));
  }
  return parts.join(',');
}

export function parseInitTrackInfo(initBytes: Uint8Array): TrackInitInfo | undefined {
  try {
    const top = parseBoxes(initBytes);
    const moov = findBox(top, 'moov');
    if (!moov) {
      return undefined;
    }
    const moovChildren = childBoxes(moov);
    let videoTrackId = 0;
    let videoScale = 0;
    let audioTrackId = 0;
    let audioScale = 0;
    let audioSignature = '';
    for (let i = 0; i < moovChildren.length; i++) {
      if (moovChildren[i].type !== 'trak') {
        continue;
      }
      const trakChildren = childBoxes(moovChildren[i].data);
      const tkhd = findBox(trakChildren, 'tkhd');
      const mdia = findBox(trakChildren, 'mdia');
      if (!tkhd || !mdia) {
        continue;
      }
      const tkhdView = new DataView(tkhd.buffer, tkhd.byteOffset, tkhd.byteLength);
      const idOffset = tkhd[8] === 1 ? 28 : 20;
      if (idOffset + 4 > tkhd.length) {
        continue;
      }
      const trackId = tkhdView.getUint32(idOffset);
      const mdiaChildren = childBoxes(mdia);
      const hdlr = findBox(mdiaChildren, 'hdlr');
      const mdhd = findBox(mdiaChildren, 'mdhd');
      if (!hdlr || !mdhd || hdlr.length < 20) {
        continue;
      }
      const handler = readAscii(hdlr, 16);
      const mdhdView = new DataView(mdhd.buffer, mdhd.byteOffset, mdhd.byteLength);
      const scaleOffset = mdhd[8] === 1 ? 28 : 20;
      if (scaleOffset + 4 > mdhd.length) {
        continue;
      }
      const scale = mdhdView.getUint32(scaleOffset);
      if (!scale) {
        continue;
      }
      if (handler === 'vide') {
        videoTrackId = trackId;
        videoScale = scale;
      } else if (handler === 'soun') {
        audioTrackId = trackId;
        audioScale = scale;
        const minf = findBox(mdiaChildren, 'minf');
        const stbl = minf ? findBox(childBoxes(minf), 'stbl') : undefined;
        const stsd = stbl ? findBox(childBoxes(stbl), 'stsd') : undefined;
        if (stsd) {
          audioSignature = scale.toString() + ':' + bytesSignature(stsd);
        }
      }
    }
    if (!videoTrackId || !videoScale || !audioTrackId || !audioScale) {
      return undefined;
    }
    let audioDefaultDuration = 0;
    let audioDefaultSize = 0;
    let audioDefaultFlags = 0;
    const mvex = findBox(moovChildren, 'mvex');
    if (mvex) {
      const mvexChildren = childBoxes(mvex);
      for (let i = 0; i < mvexChildren.length; i++) {
        if (mvexChildren[i].type !== 'trex' || mvexChildren[i].data.length < 32) {
          continue;
        }
        const trex = mvexChildren[i].data;
        const dv = new DataView(trex.buffer, trex.byteOffset, trex.byteLength);
        if (dv.getUint32(12) === audioTrackId) {
          audioDefaultDuration = dv.getUint32(20);
          audioDefaultSize = dv.getUint32(24);
          audioDefaultFlags = dv.getUint32(28);
          break;
        }
      }
    }
    return {
      videoTrackId,
      videoScale,
      audioTrackId,
      audioScale,
      audioDefaultDuration,
      audioDefaultSize,
      audioDefaultFlags,
      audioSignature
    };
  } catch (_) {
    return undefined;
  }
}

function parseTfhd(tfhd: Uint8Array, fallbackDuration: number, fallbackSize: number, fallbackFlags: number): TfhdDefaults | undefined {
  if (tfhd.length < 16) {
    return undefined;
  }
  const dv = new DataView(tfhd.buffer, tfhd.byteOffset, tfhd.byteLength);
  const flags = dv.getUint32(8) & 0x00ffffff;
  const trackId = dv.getUint32(12);
  let cursor = 16;
  const hasBaseDataOffset = (flags & 0x000001) !== 0;
  if (hasBaseDataOffset) {
    cursor += 8;
  }
  if ((flags & 0x000002) !== 0) {
    cursor += 4;
  }
  let defaultDuration = fallbackDuration;
  if ((flags & 0x000008) !== 0) {
    if (cursor + 4 > tfhd.length) {
      return undefined;
    }
    defaultDuration = dv.getUint32(cursor);
    cursor += 4;
  }
  let defaultSize = fallbackSize;
  if ((flags & 0x000010) !== 0) {
    if (cursor + 4 > tfhd.length) {
      return undefined;
    }
    defaultSize = dv.getUint32(cursor);
    cursor += 4;
  }
  let defaultFlags = fallbackFlags;
  if ((flags & 0x000020) !== 0) {
    if (cursor + 4 > tfhd.length) {
      return undefined;
    }
    defaultFlags = dv.getUint32(cursor);
  }
  return {
    trackId,
    flags,
    hasBaseDataOffset,
    defaultDuration,
    defaultSize,
    defaultFlags
  };
}

function parseTfdt(tfdt: Uint8Array): number {
  const version = tfdt[8];
  const dv = new DataView(tfdt.buffer, tfdt.byteOffset, tfdt.byteLength);
  if (version === 1) {
    if (tfdt.length < 20) {
      return -1;
    }
    return readUint64Safe(dv, 12);
  }
  if (tfdt.length < 16) {
    return -1;
  }
  return dv.getUint32(12);
}

function parseFragmentSamples(frag: ParsedMoof, info: TrackInitInfo): ParsedSampleRun | undefined {
  const defaults = parseTfhd(frag.tfhd, info.audioDefaultDuration, info.audioDefaultSize, info.audioDefaultFlags);
  if (!defaults || defaults.hasBaseDataOffset || frag.truns.length === 0) {
    return undefined;
  }
  const mdatView = new DataView(frag.mdat.buffer, frag.mdat.byteOffset, frag.mdat.byteLength);
  const mdatHeaderSize = mdatView.getUint32(0) === 1 ? 16 : 8;
  const samples: ParsedSample[] = [];
  let timeTicks = frag.baseTicks;
  let runningMdatOffset = mdatHeaderSize;
  let anyFlags = false;
  let anyCto = false;
  let trunVersion = 0;

  for (let t = 0; t < frag.truns.length; t++) {
    const trun = frag.truns[t];
    if (trun.length < 16) {
      return undefined;
    }
    const dv = new DataView(trun.buffer, trun.byteOffset, trun.byteLength);
    const version = trun[8];
    if (version !== 0) {
      trunVersion = version;
    }
    const flags = dv.getUint32(8) & 0x00ffffff;
    const count = dv.getUint32(12);
    if (count > 65536) {
      return undefined;
    }
    let cursor = 16;
    if ((flags & 0x000001) !== 0) {
      if (cursor + 4 > trun.length) {
        return undefined;
      }
      const dataOffset = dv.getInt32(cursor);
      cursor += 4;
      runningMdatOffset = dataOffset - frag.moof.length;
    } else if (t === 0) {
      return undefined;
    }
    let firstSampleFlags = defaults.defaultFlags;
    const hasFirstFlags = (flags & 0x000004) !== 0;
    if (hasFirstFlags) {
      if (cursor + 4 > trun.length) {
        return undefined;
      }
      firstSampleFlags = dv.getUint32(cursor);
      cursor += 4;
    }
    const hasDuration = (flags & 0x000100) !== 0;
    const hasSize = (flags & 0x000200) !== 0;
    const hasSampleFlags = (flags & 0x000400) !== 0;
    const hasCto = (flags & 0x000800) !== 0;
    if (hasSampleFlags) {
      anyFlags = true;
    }
    if (hasCto) {
      anyCto = true;
    }
    const stride = (hasDuration ? 4 : 0) + (hasSize ? 4 : 0) + (hasSampleFlags ? 4 : 0) + (hasCto ? 4 : 0);
    if (cursor + count * stride > trun.length) {
      return undefined;
    }
    for (let i = 0; i < count; i++) {
      let duration = defaults.defaultDuration;
      if (hasDuration) {
        duration = dv.getUint32(cursor);
        cursor += 4;
      }
      let size = defaults.defaultSize;
      if (hasSize) {
        size = dv.getUint32(cursor);
        cursor += 4;
      }
      let sampleFlags = i === 0 && hasFirstFlags ? firstSampleFlags : defaults.defaultFlags;
      if (hasSampleFlags) {
        sampleFlags = dv.getUint32(cursor);
        cursor += 4;
      }
      let cto = 0;
      if (hasCto) {
        cto = dv.getUint32(cursor);
        cursor += 4;
      }
      if (duration <= 0 || runningMdatOffset < mdatHeaderSize || runningMdatOffset + size > frag.mdat.length) {
        return undefined;
      }
      samples.push({
        timeTicks,
        duration,
        size,
        flags: sampleFlags,
        cto,
        mdatOffset: runningMdatOffset
      });
      timeTicks += duration;
      runningMdatOffset += size;
    }
  }
  return {
    samples,
    hasFlags: anyFlags,
    hasCto: anyCto,
    trunVersion
  };
}

function parseSegmentFragments(bytes: Uint8Array, info: TrackInitInfo): ParsedMoof[] | undefined {
  const boxes = parseBoxes(bytes);
  const result: ParsedMoof[] = [];
  for (let i = 0; i + 1 < boxes.length; i++) {
    if (boxes[i].type !== 'moof') {
      continue;
    }
    if (boxes[i + 1].type !== 'mdat') {
      return undefined;
    }
    const moof = boxes[i].data;
    const mdat = boxes[i + 1].data;
    const moofChildren = childBoxes(moof);
    const traf = findBox(moofChildren, 'traf');
    if (!traf) {
      return undefined;
    }
    const trafChildren = childBoxes(traf);
    const tfhd = findBox(trafChildren, 'tfhd');
    const tfdt = findBox(trafChildren, 'tfdt');
    if (!tfhd || !tfdt) {
      return undefined;
    }
    const truns: Uint8Array[] = [];
    for (let j = 0; j < trafChildren.length; j++) {
      if (trafChildren[j].type === 'trun') {
        truns.push(trafChildren[j].data);
      }
    }
    const tfhdView = new DataView(tfhd.buffer, tfhd.byteOffset, tfhd.byteLength);
    if (tfhd.length < 16) {
      return undefined;
    }
    const trackId = tfhdView.getUint32(12);
    const scale = trackId === info.videoTrackId ? info.videoScale :
      trackId === info.audioTrackId ? info.audioScale : 0;
    if (!scale) {
      return undefined;
    }
    const baseTicks = parseTfdt(tfdt);
    if (baseTicks < 0) {
      return undefined;
    }
    const defaults = parseTfhd(tfhd,
      trackId === info.audioTrackId ? info.audioDefaultDuration : 0,
      trackId === info.audioTrackId ? info.audioDefaultSize : 0,
      trackId === info.audioTrackId ? info.audioDefaultFlags : 0);
    if (!defaults) {
      return undefined;
    }
    let durationTicks = 0;
    for (let t = 0; t < truns.length; t++) {
      const trun = truns[t];
      if (trun.length < 16) {
        return undefined;
      }
      const dv = new DataView(trun.buffer, trun.byteOffset, trun.byteLength);
      const flags = dv.getUint32(8) & 0x00ffffff;
      const count = dv.getUint32(12);
      if ((flags & 0x000100) === 0) {
        durationTicks += count * defaults.defaultDuration;
      } else {
        const start = 16 + ((flags & 0x000001) !== 0 ? 4 : 0) + ((flags & 0x000004) !== 0 ? 4 : 0);
        const stride = 4 + ((flags & 0x000200) !== 0 ? 4 : 0) + ((flags & 0x000400) !== 0 ? 4 : 0) +
          ((flags & 0x000800) !== 0 ? 4 : 0);
        if (start + count * stride > trun.length) {
          return undefined;
        }
        for (let n = 0; n < count; n++) {
          durationTicks += dv.getUint32(start + n * stride);
        }
      }
    }
    result.push({
      moof,
      mdat,
      trackId,
      baseTicks,
      at: baseTicks / scale,
      end: (baseTicks + durationTicks) / scale,
      tfhd,
      truns
    });
    i++;
  }
  return result;
}

function buildTrimmedAudioFragment(frag: ParsedMoof, info: TrackInitInfo,
  minTimeTicks: number, maxTimeTicks?: number): BuiltFragment | undefined {
  const parsed = parseFragmentSamples(frag, info);
  if (!parsed || parsed.samples.length === 0) {
    return undefined;
  }
  const kept: ParsedSample[] = [];
  for (let i = 0; i < parsed.samples.length; i++) {
    const sample = parsed.samples[i];
    if (sample.timeTicks < minTimeTicks) {
      continue;
    }
    if (maxTimeTicks !== undefined && sample.timeTicks + Math.floor(sample.duration / 2) > maxTimeTicks) {
      break;
    }
    kept.push(sample);
  }
  if (kept.length === 0) {
    return undefined;
  }
  const newBaseTicks = kept[0].timeTicks;
  let totalPayloadBytes = 0;
  let totalDurationTicks = 0;
  for (let i = 0; i < kept.length; i++) {
    totalPayloadBytes += kept[i].size;
    totalDurationTicks += kept[i].duration;
  }

  // Copy tfhd with default-base-is-moof (0x020000) enabled.
  const newTfhd = frag.tfhd.slice();
  const tfhdView = new DataView(newTfhd.buffer);
  const tfhdFlags = (tfhdView.getUint32(8) & 0x00ffffff) | 0x020000;
  tfhdView.setUint32(8, tfhdFlags);

  // Build tfdt (v0 for 32-bit, v1 for >32-bit timestamps).
  let newTfdt: Uint8Array;
  if (newBaseTicks > 0xffffffff) {
    const body = new Uint8Array(12);
    const dv = new DataView(body.buffer);
    dv.setUint32(0, 0x01000000);
    writeUint64Safe(dv, 4, newBaseTicks);
    newTfdt = makeBox('tfdt', [body]);
  } else {
    const body = new Uint8Array(8);
    const dv = new DataView(body.buffer);
    dv.setUint32(0, 0);
    dv.setUint32(4, newBaseTicks >>> 0);
    newTfdt = makeBox('tfdt', [body]);
  }

  // Build a self-contained trun with explicit data_offset, sample_duration, and sample_size.
  let trunFlags = 0x000001 | 0x000100 | 0x000200;
  if (parsed.hasFlags) {
    trunFlags |= 0x000400;
  }
  if (parsed.hasCto) {
    trunFlags |= 0x000800;
  }
  const entryStride = 8 + (parsed.hasFlags ? 4 : 0) + (parsed.hasCto ? 4 : 0);
  const trunBody = new Uint8Array(12 + kept.length * entryStride);
  const trunView = new DataView(trunBody.buffer);
  trunView.setUint32(0, ((parsed.trunVersion & 0xff) << 24) | trunFlags);
  trunView.setUint32(4, kept.length);
  let cursor = 12;
  for (let i = 0; i < kept.length; i++) {
    const sample = kept[i];
    trunView.setUint32(cursor, sample.duration >>> 0);
    cursor += 4;
    trunView.setUint32(cursor, sample.size >>> 0);
    cursor += 4;
    if (parsed.hasFlags) {
      trunView.setUint32(cursor, sample.flags >>> 0);
      cursor += 4;
    }
    if (parsed.hasCto) {
      trunView.setUint32(cursor, sample.cto >>> 0);
      cursor += 4;
    }
  }
  const newTrun = makeBox('trun', [trunBody]);

  const mfhdBody = new Uint8Array(8);
  new DataView(mfhdBody.buffer).setUint32(4, 1);
  const newMfhd = makeBox('mfhd', [mfhdBody]);
  const newTraf = makeBox('traf', [newTfhd, newTfdt, newTrun]);
  const newMoof = makeBox('moof', [newMfhd, newTraf]);

  const dataOffsetPos = 8 + newMfhd.length + 8 + newTfhd.length + newTfdt.length + 16;
  new DataView(newMoof.buffer).setInt32(dataOffsetPos, newMoof.length + 8);

  const payload = new Uint8Array(totalPayloadBytes);
  let payloadOffset = 0;
  for (let i = 0; i < kept.length; i++) {
    const sample = kept[i];
    payload.set(frag.mdat.subarray(sample.mdatOffset, sample.mdatOffset + sample.size), payloadOffset);
    payloadOffset += sample.size;
  }
  const newMdat = makeBox('mdat', [payload]);

  return {
    at: newBaseTicks / info.audioScale,
    end: (newBaseTicks + totalDurationTicks) / info.audioScale,
    baseTicks: newBaseTicks,
    moof: newMoof,
    mdat: newMdat
  };
}

function setMfhdSequence(moof: Uint8Array, sequenceNumber: number): Uint8Array {
  const copy = moof.slice();
  const boxes = childBoxes(copy);
  for (let i = 0; i < boxes.length; i++) {
    if (boxes[i].type === 'mfhd' && boxes[i].data.length >= 16) {
      new DataView(copy.buffer, copy.byteOffset + boxes[i].start, 16).setUint32(12, sequenceNumber >>> 0);
      break;
    }
  }
  return copy;
}

interface CoverState {
  targetFrags: ParsedMoof[];
  videoStart: number;
  minTimeTicks: number;
  earliestCovered: number;
  earliestCoveredTicks?: number;
  added: BuiltFragment[];
}

function initCoverState(targetBytes: Uint8Array, targetInfo: TrackInitInfo): CoverState | AudioCoverResult {
  const targetFrags = parseSegmentFragments(targetBytes, targetInfo);
  if (!targetFrags || targetFrags.length === 0) {
    return { bytes: targetBytes, covered: false, addedFragments: 0, audioStart: -1, videoStart: -1 };
  }
  let videoStart = Infinity;
  let firstAudioStart = Infinity;
  let firstAudioTicks: number | undefined = undefined;
  for (let i = 0; i < targetFrags.length; i++) {
    const frag = targetFrags[i];
    if (frag.trackId === targetInfo.videoTrackId && frag.at < videoStart) {
      videoStart = frag.at;
    } else if (frag.trackId === targetInfo.audioTrackId && frag.at < firstAudioStart) {
      firstAudioStart = frag.at;
      firstAudioTicks = frag.baseTicks;
    }
  }
  if (!Number.isFinite(videoStart)) {
    return { bytes: targetBytes, covered: false, addedFragments: 0, audioStart: -1, videoStart: -1 };
  }
  if (firstAudioStart <= videoStart + 0.05) {
    return { bytes: targetBytes, covered: true, addedFragments: 0, audioStart: firstAudioStart, videoStart };
  }
  return {
    targetFrags,
    videoStart,
    minTimeTicks: Math.ceil(videoStart * targetInfo.audioScale),
    earliestCovered: firstAudioStart,
    earliestCoveredTicks: firstAudioTicks,
    added: []
  };
}

function absorbPreviousSegment(state: CoverState, targetInfo: TrackInitInfo, prev: PreviousSegmentData): boolean {
  if (prev.info.audioTrackId !== targetInfo.audioTrackId ||
    prev.info.audioScale !== targetInfo.audioScale ||
    (targetInfo.audioSignature && prev.info.audioSignature &&
      prev.info.audioSignature !== targetInfo.audioSignature)) {
    return false;
  }
  const prevFrags = parseSegmentFragments(prev.bytes, prev.info);
  if (!prevFrags) {
    return true;
  }
  let prevMaxEnd = 0;
  for (let i = prevFrags.length - 1; i >= 0; i--) {
    const frag = prevFrags[i];
    if (frag.end > prevMaxEnd) {
      prevMaxEnd = frag.end;
    }
    if (frag.trackId !== targetInfo.audioTrackId) {
      continue;
    }
    if (frag.end <= state.videoStart + 0.005) {
      continue;
    }
    if (Number.isFinite(state.earliestCovered) && frag.at >= state.earliestCovered - 0.005) {
      continue;
    }
    const sliced = buildTrimmedAudioFragment(frag, targetInfo, state.minTimeTicks, state.earliestCoveredTicks);
    if (sliced) {
      state.added.push(sliced);
      if (sliced.at < state.earliestCovered) {
        state.earliestCovered = sliced.at;
        state.earliestCoveredTicks = sliced.baseTicks;
      }
    }
  }
  if (state.earliestCovered <= state.videoStart + 0.05) {
    return false;
  }
  return !(prevMaxEnd > 0 && prevMaxEnd < state.videoStart - 30);
}

function finalizeCoverState(state: CoverState, targetBytes: Uint8Array): AudioCoverResult {
  if (state.added.length === 0) {
    return {
      bytes: targetBytes,
      covered: false,
      addedFragments: 0,
      audioStart: state.earliestCovered,
      videoStart: state.videoStart
    };
  }
  const combined: BuiltFragment[] = [];
  for (let i = 0; i < state.targetFrags.length; i++) {
    combined.push({
      at: state.targetFrags[i].at,
      end: state.targetFrags[i].end,
      baseTicks: state.targetFrags[i].baseTicks,
      moof: state.targetFrags[i].moof,
      mdat: state.targetFrags[i].mdat
    });
  }
  for (let i = 0; i < state.added.length; i++) {
    combined.push(state.added[i]);
  }
  combined.sort((left, right) => left.at - right.at);

  const outputParts: Uint8Array[] = [];
  for (let i = 0; i < combined.length; i++) {
    outputParts.push(setMfhdSequence(combined[i].moof, i + 1), combined[i].mdat);
  }
  return {
    bytes: concatBytes(outputParts),
    covered: state.earliestCovered <= state.videoStart + 0.05,
    addedFragments: state.added.length,
    audioStart: state.earliestCovered,
    videoStart: state.videoStart
  };
}

function isCoverResult(value: CoverState | AudioCoverResult): boolean {
  return (value as AudioCoverResult).bytes !== undefined;
}

export async function ensureResumeSegmentAudio(
  targetBytes: Uint8Array,
  targetInfo: TrackInitInfo,
  readPrevious: (backSteps: number) => Promise<PreviousSegmentData | undefined>,
  maxLookback: number = 16
): Promise<AudioCoverResult> {
  const init = initCoverState(targetBytes, targetInfo);
  if (isCoverResult(init)) {
    return init as AudioCoverResult;
  }
  const state = init as CoverState;
  for (let step = 1; step <= maxLookback; step++) {
    const prev = await readPrevious(step);
    if (!prev || !absorbPreviousSegment(state, targetInfo, prev)) {
      break;
    }
  }
  return finalizeCoverState(state, targetBytes);
}

export function ensureResumeSegmentAudioSync(
  targetBytes: Uint8Array,
  targetInfo: TrackInitInfo,
  readPrevious: (backSteps: number) => PreviousSegmentData | undefined,
  maxLookback: number = 16
): AudioCoverResult {
  const init = initCoverState(targetBytes, targetInfo);
  if (isCoverResult(init)) {
    return init as AudioCoverResult;
  }
  const state = init as CoverState;
  for (let step = 1; step <= maxLookback; step++) {
    const prev = readPrevious(step);
    if (!prev || !absorbPreviousSegment(state, targetInfo, prev)) {
      break;
    }
  }
  return finalizeCoverState(state, targetBytes);
}
