// Records for the keyboard. Swift calls start(), stop() and, once a second, beat(); it gets
// {event: 'ready' | 'started' | 'stopped', reason} and {samples: <base64>}.

const RATE = 16000;
const CHUNKS_PER_SECOND = 30;
// Without a beat for this long the keyboard is gone, and nobody would turn the microphone off.
const PATIENCE_MS = 3000;

const keyboard = window.webkit.messageHandlers.microphone;
let recording = null;
let attempt = -1; // QA
const info = (text) => keyboard.postMessage({ info: `#${attempt} ${text}` }); // QA

function toBase64(buffer) {
  return btoa(String.fromCharCode(...new Uint8Array(buffer)));
}

function stop(reason = 'requested') {
  if (!recording) return;
  const { stream, context } = recording;
  recording = null;
  stream?.getTracks().forEach((track) => track.stop());
  context?.close();
  keyboard.postMessage({ event: 'stopped', reason });
}

function beat() {
  if (recording) recording.beatAt = performance.now();
}

async function start() {
  stop('restarted');
  const mine = { beatAt: performance.now() };
  recording = mine;
  const stopMine = (reason) => {
    if (recording === mine) stop(reason);
  };
  try {
    attempt += 1;
    if (navigator.audioSession && attempt % 4 !== 3) navigator.audioSession.type = 'play-and-record';
    const off = { echoCancellation: false, noiseSuppression: false, autoGainControl: false };
    const audio = [off, true, { echoCancellation: true }, off][attempt % 4];
    info(`constraints ${JSON.stringify(audio)} visible=${document.visibilityState} focus=${document.hasFocus()} session=${navigator.audioSession?.type}/${navigator.audioSession?.state}`);
    mine.stream = await navigator.mediaDevices.getUserMedia({ audio });
    if (recording !== mine) {
      mine.stream.getTracks().forEach((track) => track.stop());
      return;
    }
    const qa = mine.stream.getAudioTracks()[0];
    const show = (when) => info(`${when} label=${qa.label} muted=${qa.muted} enabled=${qa.enabled} state=${qa.readyState} context=${mine.context?.state} rate=${mine.context?.sampleRate} time=${mine.context?.currentTime} visible=${document.visibilityState} session=${navigator.audioSession?.state} settings=${JSON.stringify(qa.getSettings())}`);
    qa.onmute = () => show('MUTE');
    qa.onunmute = () => show('UNMUTE');
    show('opened');
    info('devices ' + JSON.stringify(await navigator.mediaDevices.enumerateDevices()));
    let qaPeak = 0, qaChunks = 0;
    mine.stream.getAudioTracks()[0].onended = () => stopMine('interrupted');

    // Not earlier: an idle context would already take the sound from other apps.
    const context = new AudioContext();
    mine.context = context;
    await context.audioWorklet.addModule('downsampler.js');
    await context.resume();
    if (recording !== mine) return;
    context.onstatechange = () => {
      if (context.state !== 'running') stopMine('interrupted');
    };

    const processorOptions = { rate: RATE, chunkLength: Math.floor(RATE / CHUNKS_PER_SECOND) };
    const downsampler = new AudioWorkletNode(context, 'downsampler', { processorOptions });
    downsampler.port.onmessage = ({ data }) => {
      if (recording !== mine) return;
      if (performance.now() - mine.beatAt > PATIENCE_MS) return stop('abandoned');
      for (const s of new Int16Array(data)) qaPeak = Math.max(qaPeak, Math.abs(s));
      if (++qaChunks % 45 === 0) { show(`peak=${qaPeak} chunks=${qaChunks}`); qaPeak = 0; }
      keyboard.postMessage({ samples: toBase64(data) });
    };
    // WebKit only runs nodes that lead to the output, so this one leads there silently.
    const silence = new GainNode(context, { gain: 0 });
    context.createMediaStreamSource(mine.stream).connect(downsampler);
    downsampler.connect(silence).connect(context.destination);

    keyboard.postMessage({ event: 'started' });
  } catch (error) {
    stopMine(`${error.name}: ${error.message}`);
  }
}

addEventListener('pagehide', () => stop('abandoned'));
keyboard.postMessage({ event: 'ready' });
