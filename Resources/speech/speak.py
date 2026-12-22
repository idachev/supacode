"""Turns text into spoken parts for Supacode. One JSON object per line on stdin and on stdout.

request   {"id": 1, "text": "...", "block": 0, "sentence": 0, "speed": 1.65, "seconds": 15, "out": "/path/part.m4a"}
answer    {"id": 1, "seconds": 3.2, "next": [0, 1]}    `next` is null after the last sentence
          {"id": 1, "error": "sentence"}               the reason, never the text
first     {"ready": true}                              once the model is loaded

A part starts at a sentence of a block (a line of the text) and holds whole sentences for up to
`seconds` of sound. `speed` 1.0 is the voice's own pace. The text comes with every request, so a new process can go on where a dead one stopped.
"""
import functools
import json
import os
import re
import subprocess
import sys
import wave

import numpy as np
from bgmtts3_fast import SR, TTS
from bgmtts3_fast.base import _sentences

VOICE = "man3"
THREADS = 4
MAX_SENTENCE = 300
MAX_SILENCE = 2.0
# The model answers the same input with the same sound, so a retry changes the speed a little.
ATTEMPTS = (1.0, 0.98, 1.02, 0.96)


class SentenceError(Exception):
    pass


def split_long(sentence):
    """A sentence with no end mark for hundreds of letters would take one huge run of the model."""
    pieces = []
    while len(sentence) > MAX_SENTENCE:
        head = sentence[:MAX_SENTENCE]
        cut = max(head.rfind(mark) + 1 for mark in (",", ";", ":"))
        if cut < MAX_SENTENCE // 3:
            cut = head.rfind(" ") + 1 or MAX_SENTENCE
        pieces.append(sentence[:cut].strip())
        sentence = sentence[cut:]
    return [piece for piece in pieces + [sentence.strip()] if re.search(r"\w", piece)]


def longest_silence(sound):
    window = SR // 100
    count = len(sound) // window
    if count == 0:
        return 0.0
    level = np.abs(sound[: count * window].reshape(count, window)).max(1)
    longest = run = 0
    for quiet in level < 1e-3:
        run = run + 1 if quiet else 0
        longest = max(longest, run)
    return longest / 100


def is_broken(sound):
    return len(sound) == 0 or not np.isfinite(sound).all() or longest_silence(sound) > MAX_SILENCE


class Speaker:
    def __init__(self, model_dir):
        self.tts = TTS(model_dir=model_dir, small=True, threads=THREADS)
        self.sentences = functools.lru_cache(maxsize=64)(self._sentences)

    def _sentences(self, block):
        return [piece for sentence in _sentences(self.tts._marked(block)) for piece in split_long(sentence)]

    def sentence(self, text, speed):
        for factor in ATTEMPTS:
            sound = self.tts._sentence(text, speed * factor, VOICE, None, 1.0, 0.0)
            if not is_broken(sound):
                return sound
        raise SentenceError

    def part(self, blocks, block, sentence, speed, limit):
        """The sound of the next sentences, and where the part after it starts."""
        pieces, length = [], 0
        while block < len(blocks):
            sentences = self.sentences(blocks[block])
            while sentence < len(sentences):
                if length and length >= limit * SR:
                    return np.concatenate(pieces), [block, sentence]
                pieces.append(self.sentence(sentences[sentence], speed))
                length += len(pieces[-1])
                sentence += 1
            block, sentence = block + 1, 0
        return (np.concatenate(pieces) if pieces else np.zeros(0, np.float32)), None


def write_m4a(sound, path):
    plain = path + ".wav"
    packed = path + ".tmp"
    try:
        with wave.open(plain, "wb") as out:
            out.setnchannels(1)
            out.setsampwidth(2)
            out.setframerate(SR)
            out.writeframes((np.clip(sound, -1, 1) * 32767).astype("<i2").tobytes())
        command = ["/usr/bin/afconvert", "-f", "m4af", "-d", "aac", "-b", "48000", plain, packed]
        subprocess.run(command, check=True, timeout=10, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        os.replace(packed, path)
    finally:
        for leftover in (plain, packed):
            if os.path.exists(leftover):
                os.unlink(leftover)


def answer(speaker, request):
    blocks = [line for line in request["text"].split("\n") if line.strip()]
    sound, following = speaker.part(blocks, request["block"], request["sentence"], request["speed"], request["seconds"])
    if len(sound) == 0:
        return {"error": "empty"}
    write_m4a(sound, request["out"])
    return {"seconds": round(len(sound) / SR, 3), "next": following}


def main():
    # Its own group, so whoever ends this process ends what it started too.
    os.setpgid(0, 0)
    # Whatever a library prints must not land between the answers.
    answers = os.fdopen(os.dup(1), "w", encoding="utf-8")
    os.dup2(2, 1)

    def send(message):
        answers.write(json.dumps(message) + "\n")
        answers.flush()

    speaker = Speaker(sys.argv[1])
    send({"ready": True})
    for line in sys.stdin:
        request = json.loads(line)
        try:
            result = answer(speaker, request)
        except SentenceError:
            result = {"error": "sentence"}
        except Exception as error:  # The type only: a message may quote the text.
            result = {"error": type(error).__name__}
        send({"id": request["id"], **result})


if __name__ == "__main__":
    main()
