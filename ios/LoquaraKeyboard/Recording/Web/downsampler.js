// Runs on the audio thread. Turns the microphone's signal into chunks of 16-bit samples at `rate`.
class Downsampler extends AudioWorkletProcessor {
  constructor({ processorOptions: { rate, chunkLength } }) {
    super();
    this.step = sampleRate / rate;
    this.chunkLength = chunkLength;
    this.position = 0;
    this.sum = 0;
    this.count = 0;
    this.startChunk();
  }

  startChunk() {
    this.chunk = new Int16Array(this.chunkLength);
    this.length = 0;
  }

  process([channels]) {
    for (const sample of channels[0] ?? []) {
      this.sum += sample;
      this.count += 1;
      this.position += 1;
      if (this.position < this.step) continue;
      const average = this.sum / this.count;
      this.sum = 0;
      this.count = 0;
      // More than once when the microphone is slower than `rate`, as over old Bluetooth.
      while (this.position >= this.step) {
        this.position -= this.step;
        this.add(average);
      }
    }
    return true;
  }

  add(value) {
    this.chunk[this.length] = Math.round(Math.max(-1, Math.min(1, value)) * 32767);
    this.length += 1;
    if (this.length === this.chunkLength) {
      this.port.postMessage(this.chunk.buffer, [this.chunk.buffer]);
      this.startChunk();
    }
  }
}

registerProcessor('downsampler', Downsampler);
