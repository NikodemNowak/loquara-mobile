// Records for the keyboard. Swift calls start(), stop() and, once a second, beat(); it gets
// {event: 'ready' | 'started' | 'stopped', reason} and {samples: <base64>}.

const RATE = 16000;
const CHUNKS_PER_SECOND = 30;
// Without a beat for this long the keyboard is gone, and nobody would turn the microphone off.
const PATIENCE_MS = 3000;
// A message or an alarm may take the sound for a moment.
const INTERRUPTION_MS = 5000;

const keyboard = window.webkit.messageHandlers.microphone;
let recording = null;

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
  if (!recording) return;
  recording.beatAt = performance.now();
  goOn();
}

// WebKit does not always continue by itself after another sound.
function goOn() {
  const { context, isRunning } = recording;
  if (!isRunning) return;
  if (context.state === 'running') {
    recording.pausedAt = null;
    return;
  }
  recording.pausedAt ??= performance.now();
  if (performance.now() - recording.pausedAt > INTERRUPTION_MS) return stop('interrupted');
  context.resume().catch(() => {});
}

async function start() {
  stop('restarted');
  const mine = { beatAt: performance.now() };
  recording = mine;
  const stopMine = (reason) => {
    if (recording === mine) stop(reason);
  };
  try {
    if (navigator.audioSession) navigator.audioSession.type = 'play-and-record';
    const audio = { echoCancellation: false, noiseSuppression: false, autoGainControl: false };
    mine.stream = await navigator.mediaDevices.getUserMedia({ audio });
    if (recording !== mine) {
      mine.stream.getTracks().forEach((track) => track.stop());
      return;
    }
    const [track] = mine.stream.getAudioTracks();
    track.onended = () => stopMine('interrupted');

    // Not earlier: an idle context would already take the sound from other apps.
    const context = new AudioContext();
    mine.context = context;
    await context.audioWorklet.addModule('downsampler.js');
    await context.resume();
    if (recording !== mine) return;
    mine.isRunning = true;
    context.onstatechange = () => {
      if (recording === mine) goOn();
    };

    const processorOptions = { rate: RATE, chunkLength: Math.floor(RATE / CHUNKS_PER_SECOND) };
    const downsampler = new AudioWorkletNode(context, 'downsampler', { processorOptions });
    downsampler.port.onmessage = ({ data }) => {
      if (recording !== mine) return;
      if (performance.now() - mine.beatAt > PATIENCE_MS) return stop('abandoned');
      // A track that failed goes on as silence and does not always say so.
      if (track.readyState === 'ended') return stop('interrupted');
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
