"""Hands-free listening for planners without a realtime voice model.

    mic PCM -> local VAD -> one utterance -> speech-to-text -> Session.start

Specs: `local:hands-free` transcribes on this computer with the
model `--stt` names (audio/local_speech.py),
`deepseek:hands-free` with DeepSeek. It takes the place of `LiveAgent` in the session
but has no model of its own: each utterance becomes an ordinary task for the
planner, with the same safety gate, confirmations and modes. `OPEN_MIC` tells
the planner to do nothing when the words were not meant for it.

Every utterance is transcribed while this is on, and its text goes to the
planner, which decides whether it was a request.
"""
from __future__ import annotations

import asyncio
import re
import unicodedata

from ..audio import local_speech
from ..audio.stt import DeepSeekTranscription
from ..audio.vad import EnergyVAD
from ..config import split_spec
from ..providers.base import ProviderError

OPEN_MIC = (
    "Always-open microphone: this may be other people, a video or thinking aloud. If it is a question you can "
    "answer in words, not something to change on this Mac, do nothing else: answer briefly with tooltip X Y "
    '\"...\" when offered (else say "..."), then done "Answered". If it asks no question and no action on this '
    'Mac, do nothing and write only done "Not for me". Speech recognition errs on first words: when it sounds '
    'like a short app/screen order ("fish me Chrome" = French "affiche-moi Chrome"), do the likely order.'
)
RATE = 24_000
HANGOVER_MS = 700  # a pause inside a sentence must not end it
MAX_UTTERANCE_S = 30.0
MIN_SPEECH_S = 0.3  # shorter sounds are clicks and coughs, not words
MAX_FAILURES = 3

STOP = re.compile(r"^(?:stop|stoppe|arrete|annule|cancel|pause)(?: (?:tout|toi|ca|it|now|everything))?$")


def fold(text: str) -> str:
    """Lower case without accents, one character per input character."""
    return "".join((unicodedata.normalize("NFD", c)[0].lower() or c)[0] for c in text)


def is_stop(text: str) -> bool:
    return bool(STOP.match(" ".join(re.findall(r"\w+", fold(text)))))


def is_hands_free(spec: str) -> bool:
    return split_spec(spec)[0] in ("deepseek", "local")


class HandsFree:
    max_fps = 0.0  # frames only go out with a task

    def __init__(self, session, stt, name):
        self.s = session
        self.stt = stt
        self.name = name
        self.backend = self  # the session reads `live.backend.name`
        self.vad = EnergyVAD(rate=RATE, hangover_ms=HANGOVER_MS, max_utterance_s=MAX_UTTERANCE_S)
        self.audio_q: asyncio.Queue[bytes] = asyncio.Queue(maxsize=500)
        self.utterances: asyncio.Queue[bytes] = asyncio.Queue(maxsize=4)
        self.failures = 0
        self.generation = 0  # bumped by a stop: transcripts from before it are dropped
        self.loops: list[asyncio.Task] = []

    async def start(self) -> None:
        self.loops = [asyncio.create_task(self._listen()), asyncio.create_task(self._transcribe())]

    async def close(self) -> None:
        for t in self.loops:
            t.cancel()
        await asyncio.gather(*self.loops, return_exceptions=True)

    def cancel_tools(self) -> None:
        """A stop: forget what was said before it."""
        self.generation += 1
        while not self.utterances.empty():
            self.utterances.get_nowait()

    def feed_audio(self, pcm: bytes) -> None:
        try:
            self.audio_q.put_nowait(pcm)
        except asyncio.QueueFull:
            pass

    async def _listen(self) -> None:
        while True:
            for ev in self.vad.feed(await self.audio_q.get()):
                if ev.kind == "start":
                    await self.s.emit("live.activity", who="user", active=True)
                elif ev.kind == "end":
                    await self.s.emit("live.activity", who="user", active=False)
                    if len(ev.pcm) / 2 / RATE - HANGOVER_MS / 1000 >= MIN_SPEECH_S and not self.utterances.full():
                        self.utterances.put_nowait(ev.pcm)

    async def _transcribe(self) -> None:
        while True:
            pcm = await self.utterances.get()
            if self.s.guard_tripped():
                continue
            generation = self.generation
            try:
                text = await self.stt.transcribe(pcm, RATE)
                self.failures = 0
            except Exception as exc:
                self.s.last_error = f"hands-free: {type(exc).__name__}: {exc}"[:300]  # local only
                self.failures += 1
                if self.failures >= MAX_FAILURES:
                    # From another task: live_stop() cancels this one.
                    self.ending = asyncio.create_task(self._give_up())
                    return
                continue
            if generation == self.generation and not self.s.guard_tripped():
                await self._heard(text)

    async def _give_up(self) -> None:
        if self.s.live is self:
            await self.s.live_stop(notify=False)
            await self.s.emit("live.state", on=False, provider=self.name,
                              error="Live stopped: speech-to-text does not work. " + (
                                  "Check the speech model in Settings > Voice." if self.name.startswith("local")
                                  else "Check your DeepSeek key, credit and network."))

    async def _heard(self, text: str) -> None:
        s = self.s
        request = text.strip()
        if not re.search(r"\w", request):
            return
        working = s.job is not None and not s.job.done()
        if is_stop(request):
            if working:
                await s.stop()
            return
        await s.emit("live.transcript", role="user", text=request[-400:], final=True)
        if working:
            await s.emit("live.transcript", role="agent", text="Still working. Say “stop” first.", final=True)
            return
        s.request_pointer = None  # no pointer comes with hands-free speech
        try:
            await s.start(request, hint=OPEN_MIC)
        except Exception as exc:
            s.last_error = f"hands-free: {type(exc).__name__}: {exc}"[:300]
            await s.emit("error", code="audio", message="Cannot start this task")


async def create(session, config, spec: str) -> HandsFree:
    if split_spec(spec)[0] == "local":
        stt = local_speech.LocalTranscription(config.stt if local_speech.is_local(config.stt) else local_speech.DEFAULT)
        try:
            await stt.warm()
        except Exception as exc:
            raise ProviderError(str(exc) if isinstance(exc, local_speech.LocalSpeechError)
                                else "the speech model did not load") from exc
        return HandsFree(session, stt, "local:hands-free")
    key = config.api_key("deepseek")
    if not key:
        raise ProviderError("no DeepSeek API key (set DEEPSEEK_API_KEY)")
    return HandsFree(session, DeepSeekTranscription(key, config.base_url("deepseek")), "deepseek:hands-free")
