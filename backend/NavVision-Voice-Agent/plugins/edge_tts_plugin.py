"""
Edge-TTS plugin for livekit-agents 1.x.

Microsoft's free edge-tts service (no API key required).
MP3 audio decoded to raw S16LE PCM via miniaudio and passed to
livekit-agents' AudioEmitter at 24 kHz mono.
"""

from __future__ import annotations

import io
import logging
import uuid

import edge_tts
import miniaudio
from livekit.agents import tts, utils
from livekit.agents.types import APIConnectOptions, DEFAULT_API_CONNECT_OPTIONS

logger = logging.getLogger("navvision.tts")

_SAMPLE_RATE = 24_000
_NUM_CHANNELS = 1


class EdgeTTSPlugin(tts.TTS):
    """livekit-agents TTS plugin backed by edge-tts."""

    def __init__(self, *, voice: str = "en-US-AriaNeural") -> None:
        super().__init__(
            capabilities=tts.TTSCapabilities(streaming=False),
            sample_rate=_SAMPLE_RATE,
            num_channels=_NUM_CHANNELS,
        )
        self._voice = voice
        logger.info("EdgeTTS ready  voice=%s", voice)

    def synthesize(
        self,
        text: str,
        *,
        conn_options: APIConnectOptions = DEFAULT_API_CONNECT_OPTIONS,
    ) -> "EdgeTTSStream":
        return EdgeTTSStream(
            tts=self,
            input_text=text,
            conn_options=conn_options,
        )


class EdgeTTSStream(tts.ChunkedStream):
    """Single-synthesis stream for EdgeTTSPlugin."""

    def __init__(
        self,
        *,
        tts: EdgeTTSPlugin,
        input_text: str,
        conn_options: APIConnectOptions,
    ) -> None:
        super().__init__(tts=tts, input_text=input_text, conn_options=conn_options)
        self._voice: str = tts._voice

    async def _run(self, output_emitter: tts.AudioEmitter) -> None:  # type: ignore[override]
        """Generate TTS audio and push raw PCM to the emitter."""
        output_emitter.initialize(
            request_id=utils.shortuuid(),
            sample_rate=_SAMPLE_RATE,
            num_channels=_NUM_CHANNELS,
            mime_type="audio/pcm",
        )

        try:
            # Collect MP3 bytes from edge-tts
            mp3_buf = io.BytesIO()
            communicate = edge_tts.Communicate(self._input_text, self._voice)
            async for chunk in communicate.stream():
                if chunk["type"] == "audio":
                    mp3_buf.write(chunk["data"])

            mp3_bytes = mp3_buf.getvalue()
            if not mp3_bytes:
                logger.warning("EdgeTTS returned no audio for: %.80s", self._input_text)
                output_emitter.flush()
                return

            # Decode MP3 → S16LE PCM at target sample rate
            decoded: miniaudio.DecodedSoundFile = miniaudio.decode(
                mp3_bytes,
                output_format=miniaudio.SampleFormat.SIGNED16,
                nchannels=_NUM_CHANNELS,
                sample_rate=_SAMPLE_RATE,
            )
            pcm_bytes: bytes = bytes(decoded.samples)

            # Push all PCM data and flush
            output_emitter.push(pcm_bytes)
            output_emitter.flush()

        except Exception as exc:
            logger.error("EdgeTTS synthesis error: %s", exc, exc_info=True)
            output_emitter.flush()
