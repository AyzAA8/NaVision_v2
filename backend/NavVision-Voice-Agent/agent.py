"""
NavVision Voice Agent
LiveKit-powered voice assistant for visually impaired users.

Modules:
  - HOME        : Greeting + corner-button guidance
  - NAVIGATION  : Real-time obstacle + direction narration (pipeline texts)
  - SCENE_DESC  : Scene description narration (Groq-hosted Llama 4 Scout vision)
  - OCR         : Text extraction readout
  - VOICE_CMD   : Voice-driven module launcher + Google Maps navigation
"""

from __future__ import annotations

import asyncio
import json
import logging
import os
import random
import time
from collections import deque
from enum import Enum, auto
from typing import Optional

from dotenv import load_dotenv
from livekit import rtc
from livekit.agents import (
    Agent,
    AgentSession,
    JobContext,
    WorkerOptions,
    cli,
)
from livekit.agents import llm as agents_llm
from livekit.plugins import openai as lk_openai, silero

from plugins.edge_tts_plugin import EdgeTTSPlugin
from maps_helper import MapsHelper
import config

load_dotenv()

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s [%(levelname)s] %(name)s: %(message)s",
)
logger = logging.getLogger("navvision.agent")


# ---------------------------------------------------------------------------
# State machine
# ---------------------------------------------------------------------------

class AppState(Enum):
    HOME = auto()
    NAVIGATION = auto()
    SCENE_DESC = auto()
    OCR = auto()
    VOICE_CMD = auto()
    CONFIRMING_EXIT = auto()


# ---------------------------------------------------------------------------
# Greeting bank  (picked randomly so the user never hears the exact same line)
# ---------------------------------------------------------------------------

FIRST_GREETINGS = [
    (
        "Welcome to NavVision! I'm here to guide you through the world. "
        "Feel your device using your hands and tap the top right of your screen "
        "if you want assistance with navigation. "
        "Tap the bottom left if you want me to describe the scene around you. "
        "Tap the top left if you want me to read text. "
        "And tap in the middle of the screen if you want to speak a command to me."
    ),
    (
        "Hello! NavVision is ready. Let me walk you through your options. "
        "Top right corner starts navigation guidance. "
        "Top left opens the text reader. "
        "Bottom left describes your surroundings. "
        "And the middle of the screen lets you speak directly to me."
    ),
    (
        "Hi there, welcome! I'm NavVision, your voice guide. "
        "You have four options at your fingertips. "
        "Tap the top right to navigate, top left to read text, "
        "bottom left to describe the scene, and middle of the screen to give me a command. "
        "I'm here whenever you need me."
    ),
]

RETURN_HOME_GREETINGS = [
    (
        "You're back home. What would you like to do? "
        "Top right for navigation, top left to read text, "
        "bottom left for scene description, or middle of the screen for a voice command."
    ),
    (
        "Welcome back! I'm listening. "
        "Tap top right to navigate, top left for text reading, "
        "bottom left to describe the scene, or middle of the screen for a command."
    ),
    (
        "Home screen. I'm ready for your next instruction. "
        "Navigation is top right, text reading is top left, "
        "scene description is bottom left, and voice command is middle of the screen."
    ),
]

EXIT_CONFIRMATIONS = [
    "Just checking — would you like me to stop and return to the home screen?",
    "I heard a stop command. Shall I end this and take you back home?",
    "Do you want to end this activity and go back to the main screen?",
    "Should I stop what I'm doing and return you to home?",
    "Want me to wrap this up and head back to the home screen?",
]

CONTINUE_PHRASES = [
    "Okay, carrying on then.",
    "Got it, resuming.",
    "Alright, let's continue.",
    "Sure, keeping going.",
]

EXIT_AFFIRMATIONS = [
    "Okay, stopping that now.",
    "Alright, taking you home.",
    "Sure, heading back.",
    "Got it, returning to home screen.",
]


# ---------------------------------------------------------------------------
# Agent
# ---------------------------------------------------------------------------

class NavVisionAgent(Agent):
    """Stateful voice agent for NavVision."""

    # Features description used in scripted HOME responses
    _FEATURES_SCRIPT = (
        "NavVision has exactly four features. "
        "Top right corner is navigation, which guides you and warns you about obstacles. "
        "Top left corner is text reading, which reads any text you point your camera at. "
        "Bottom left corner is scene description, which describes your surroundings. "
        "And middle of the screen is voice command, where you can speak to me directly. "
        "Tap any corner to start that feature."
    )

    # Keywords that signal the user is asking what the app can do
    _HELP_KEYWORDS = {
        "help", "features", "options", "what can", "what do", "what does",
        "capabilities", "how do", "functions", "commands", "menu",
    }

    def __init__(self) -> None:
        super().__init__(
            instructions=(
                "You are NavVision, a voice assistant built exclusively for visually impaired users. "
                "NavVision has ONLY these four features — nothing else:\n"
                "1. Navigation (top-right corner): guides the user and warns about obstacles.\n"
                "2. Text Reading / OCR (top-left corner): reads text from the camera.\n"
                "3. Scene Description (bottom-left corner): describes the user's surroundings.\n"
                "4. Voice Command (middle of the screen): lets the user speak commands.\n"
                "IMPORTANT: Never invent or suggest features that are not in this list. "
                "If asked what you can do, list only these four features and their corner positions. "
                "Be warm, concise, and reassuring. Never use visual metaphors. "
                "Keep responses short and natural for text-to-speech."
            ),
        )
        self._state: AppState = AppState.HOME
        self._prev_state: Optional[AppState] = None

        # Navigation text debouncing
        self._nav_queue: deque[tuple[str, float]] = deque(maxlen=20)
        self._nav_task: Optional[asyncio.Task] = None
        self._last_nav_spoke: float = 0.0

        # Google Maps
        self._maps = MapsHelper(api_key=os.getenv("GOOGLE_MAPS_API_KEY", ""))
        self._current_location: Optional[tuple[float, float]] = None  # (lat, lng)

        # Reference to LiveKit room (set in entrypoint)
        self._room: Optional[rtc.Room] = None

    # ------------------------------------------------------------------
    # Lifecycle
    # ------------------------------------------------------------------

    async def on_enter(self) -> None:
        """Called once when the agent joins the session."""
        # .on() requires a sync callback; wrap async handler with create_task
        self.session.on(
            "user_input_transcribed",
            lambda evt: asyncio.create_task(self._on_user_transcribed(evt)),
        )
        await self._greet(first_time=True)

    # ------------------------------------------------------------------
    # Data channel (Flutter → Agent)
    # ------------------------------------------------------------------

    async def handle_flutter_message(self, msg: dict) -> None:
        """Route incoming JSON messages from the Flutter app."""
        event = msg.get("event", "")
        logger.info("Flutter → Agent  event=%s", event)

        if event == "module_start":
            await self._activate_module(msg.get("module", ""))

        elif event == "navigation_text":
            if self._state == AppState.NAVIGATION:
                text = msg.get("text", "").strip()
                if text:
                    self._nav_queue.append((text, time.monotonic()))

        elif event == "scene_description":
            if self._state == AppState.SCENE_DESC:
                await self._speak_scene(msg.get("text", ""))

        elif event == "ocr_text":
            if self._state == AppState.OCR:
                await self._speak_ocr(msg.get("text", ""))

        elif event == "gps_location":
            lat = msg.get("lat")
            lng = msg.get("lng")
            if lat is not None and lng is not None:
                self._current_location = (float(lat), float(lng))

        elif event == "module_error":
            await self.session.say(
                "I ran into a problem with that. Taking you back home.",
                allow_interruptions=False,
            )
            await self._go_home()

        elif event == "module_closed":
            # Flutter screen was popped (back button, system back, or any
            # other path that isn't the agent's own go_home). Resync our
            # state machine to HOME without re-speaking — the user already
            # knows they left the module.
            if self._state not in (AppState.HOME, AppState.CONFIRMING_EXIT):
                if self._nav_task and not self._nav_task.done():
                    self._nav_task.cancel()
                self._state = AppState.HOME
                self._nav_queue.clear()

    # ------------------------------------------------------------------
    # User speech interception
    # ------------------------------------------------------------------

    async def _on_user_transcribed(self, event) -> None:
        """Handle final STT transcript before the LLM sees it."""
        # UserInputTranscribedEvent fields: transcript (str), is_final (bool)
        transcript: str = event.transcript or ""
        is_final: bool = event.is_final

        if not is_final or not transcript.strip():
            return

        transcript_lc = transcript.lower().strip()
        logger.info("User said: %s  (state=%s)", transcript, self._state.name)

        # --- Stop words: trigger exit confirmation in any active module ---
        if self._state not in (AppState.HOME, AppState.CONFIRMING_EXIT):
            if self._has_stop_word(transcript_lc):
                await self._ask_exit_confirmation()
                return

        # --- Handle confirmation responses ---
        if self._state == AppState.CONFIRMING_EXIT:
            await self._handle_exit_confirmation(transcript_lc)
            return

        # --- Module-specific response ---
        if self._state == AppState.VOICE_CMD:
            await self._process_voice_command(transcript)
            return

        if self._state == AppState.SCENE_DESC:
            await self._handle_scene_response(transcript_lc)
            return

        if self._state == AppState.OCR:
            await self._handle_ocr_response(transcript_lc)
            return

        # HOME state: try to activate a module from voice, else let LLM reply
        if self._state == AppState.HOME:
            if any(kw in transcript_lc for kw in config.NAV_KEYWORDS) or "top right" in transcript_lc:
                await self._activate_module("navigation", notify_flutter=True)
                return
            if any(kw in transcript_lc for kw in config.SCENE_KEYWORDS) or "bottom left" in transcript_lc:
                await self._activate_module("scene", notify_flutter=True)
                return
            if any(kw in transcript_lc for kw in config.OCR_KEYWORDS) or "top left" in transcript_lc:
                await self._activate_module("ocr", notify_flutter=True)
                return
            if any(kw in transcript_lc for kw in config.MAPS_KEYWORDS):
                self._state = AppState.VOICE_CMD
                await self._start_maps_navigation(transcript)
                return
            if "middle of the screen" in transcript_lc or "voice" in transcript_lc or "command" in transcript_lc:
                await self._activate_module("voice_command")
                return
            # General question — LLM is constrained by instructions to only answer about the 4 features
            await self.session.generate_reply()
            return  # noqa: S3626 — keeps the if/else branches consistent

        # NAVIGATION state: user speech goes to stop-word check above;
        # non-stop speech in nav is ignored so the nav loop isn't disrupted

    # ------------------------------------------------------------------
    # Module activation
    # ------------------------------------------------------------------

    async def _activate_module(self, module: str, notify_flutter: bool = False) -> None:
        """Start the specified module."""
        logger.info("Activating module: %s", module)

        if notify_flutter and module in {"navigation", "scene", "ocr"}:
            await self._send_cmd("launch_module", module=module)

        if module == "navigation":
            self._state = AppState.NAVIGATION
            self._nav_queue.clear()
            self._last_nav_spoke = 0.0
            await self.session.say(
                "Navigation mode on. I'll guide you and warn you about obstacles. "
                "Say stop anytime to return home.",
                allow_interruptions=False,
            )
            self._restart_nav_loop()

        elif module == "scene":
            self._state = AppState.SCENE_DESC
            await self.session.say(
                "Scene description mode. Capturing a look at your surroundings, one moment.",
                allow_interruptions=False,
            )
            await self._send_cmd("capture_scene")

        elif module == "ocr":
            self._state = AppState.OCR
            await self.session.say(
                "Text reading mode. Aim your camera at the text, "
                "then say yes and I'll capture it. Shall I go ahead?",
                allow_interruptions=False,
            )
            # Capture is triggered when user says yes → _handle_ocr_response

        elif module == "voice_command":
            self._state = AppState.VOICE_CMD
            await self.session.say(
                "I'm listening. You can say navigation, scene description, "
                "read text, or tell me a place you'd like to go to.",
                allow_interruptions=False,
            )

    # ------------------------------------------------------------------
    # Navigation narration
    # ------------------------------------------------------------------

    def _restart_nav_loop(self) -> None:
        if self._nav_task and not self._nav_task.done():
            self._nav_task.cancel()
        self._nav_task = asyncio.create_task(self._nav_speak_loop())

    async def _nav_speak_loop(self) -> None:
        """
        Debounce navigation pipeline texts.
        - Warnings (close obstacles) → speak immediately, interrupt if needed
        - Direction instructions → speak latest after DEBOUNCE_SECS silence
        """
        while self._state == AppState.NAVIGATION:
            await asyncio.sleep(0.3)
            now = time.monotonic()

            # Check for urgent warnings first
            urgent = None
            remaining = deque()
            for text, ts in self._nav_queue:
                if self._is_warning(text) and (now - ts) < 2.0:
                    urgent = text
                else:
                    remaining.append((text, ts))
            self._nav_queue.clear()
            self._nav_queue.extend(remaining)

            if urgent:
                logger.info("NAV WARNING: %s", urgent)
                await self.session.say(urgent, allow_interruptions=True)
                self._last_nav_spoke = time.monotonic()
                continue

            # Directional: speak latest after debounce
            elapsed = now - self._last_nav_spoke
            if self._nav_queue and elapsed >= config.NAV_DEBOUNCE_SECS:
                # Keep only texts received in the last 3 s
                recent = [(t, ts) for t, ts in self._nav_queue if now - ts < 3.0]
                self._nav_queue.clear()
                if recent:
                    speak_text = recent[-1][0]  # most recent direction
                    logger.info("NAV direction: %s", speak_text)
                    await self.session.say(speak_text, allow_interruptions=True)
                    self._last_nav_spoke = time.monotonic()

    @staticmethod
    def _is_warning(text: str) -> bool:
        warn_words = {"careful", "warning", "obstacle", "danger", "alert", "watch out", "stop"}
        return any(w in text.lower() for w in warn_words)

    # ------------------------------------------------------------------
    # Scene description
    # ------------------------------------------------------------------

    async def _speak_scene(self, description: str) -> None:
        if not description.strip():
            await self.session.say(
                "I couldn't get a clear description. Please try again.",
                allow_interruptions=False,
            )
            return
        await self.session.say(
            f"Here is what I can see around you. {description}",
            allow_interruptions=False,
        )
        await asyncio.sleep(0.4)
        await self.session.say(
            random.choice([
                "Would you like me to describe the scene again?",
                "Shall I take another look and describe your surroundings?",
                "Do you want me to look again and tell you what I see?",
            ]),
            allow_interruptions=False,
        )

    async def _handle_scene_response(self, text: str) -> None:
        if self._is_affirmative(text):
            await self.session.say(
                "Taking another look, one moment.", allow_interruptions=False
            )
            await self._send_cmd("capture_scene")
        else:
            await self._go_home()

    # ------------------------------------------------------------------
    # OCR
    # ------------------------------------------------------------------

    async def _speak_ocr(self, text: str) -> None:
        if not text.strip():
            await self.session.say(
                "I didn't find any text in that image. "
                "Try holding the camera closer and make sure the lighting is good.",
                allow_interruptions=False,
            )
        else:
            await self.session.say(
                f"I'm going to read the text I've extracted. {text}",
                allow_interruptions=False,
            )
        await asyncio.sleep(0.4)
        await self.session.say(
            random.choice([
                "Would you like me to read more text?",
                "Shall I capture another piece of text for you?",
                "Do you want to try reading something else?",
            ]),
            allow_interruptions=False,
        )

    async def _handle_ocr_response(self, text: str) -> None:
        if self._is_affirmative(text):
            await self.session.say(
                "Capturing now, one moment.", allow_interruptions=False
            )
            await self._send_cmd("capture_ocr")
        else:
            await self._go_home()

    # ------------------------------------------------------------------
    # Voice command module
    # ------------------------------------------------------------------

    async def _process_voice_command(self, raw_text: str) -> None:
        """Classify the user's intent and launch the right module."""
        text = raw_text.lower()

        # Navigation intent
        if any(kw in text for kw in config.NAV_KEYWORDS):
            await self.session.say("Starting navigation.", allow_interruptions=False)
            await self._activate_module("navigation", notify_flutter=True)
            return

        # Scene description intent
        if any(kw in text for kw in config.SCENE_KEYWORDS):
            await self.session.say("Opening scene description.", allow_interruptions=False)
            await self._activate_module("scene", notify_flutter=True)
            return

        # OCR intent
        if any(kw in text for kw in config.OCR_KEYWORDS):
            await self.session.say("Opening text reader.", allow_interruptions=False)
            await self._activate_module("ocr", notify_flutter=True)
            return

        # Google Maps destination intent
        if any(kw in text for kw in config.MAPS_KEYWORDS):
            await self._start_maps_navigation(raw_text)
            return

        # Fallback: ask LLM to understand and respond
        await self.session.generate_reply()

    # ------------------------------------------------------------------
    # Google Maps navigation
    # ------------------------------------------------------------------

    async def _start_maps_navigation(self, user_query: str) -> None:
        """Extract destination, geocode it, get directions, begin guidance."""
        # Extract the destination phrase using the LLM
        dest_prompt = (
            f"The user said: \"{user_query}\"\n"
            "Extract only the destination name or address they want to navigate to. "
            "Return just the destination text, nothing else."
        )
        destination = await self._ask_llm(dest_prompt)
        destination = destination.strip().strip('"').strip("'")

        if not destination:
            await self.session.say(
                "I couldn't understand the destination. Could you say it again?",
                allow_interruptions=False,
            )
            return

        await self.session.say(
            f"Looking up directions to {destination}, one moment.",
            allow_interruptions=False,
        )

        if not self._maps.is_configured:
            await self.session.say(
                f"Google Maps is not configured. Please set the GOOGLE_MAPS_API_KEY. "
                f"I'll start local navigation assistance in the meantime.",
                allow_interruptions=False,
            )
            await self._send_cmd("launch_module", module="navigation")
            await self._activate_module("navigation")
            return

        # Request current GPS from Flutter
        await self._send_cmd("request_gps")
        await asyncio.sleep(1.5)  # wait for Flutter to respond

        origin = self._current_location
        if origin is None:
            await self.session.say(
                "I couldn't get your current location. "
                "Please make sure location permissions are enabled.",
                allow_interruptions=False,
            )
            return

        try:
            steps = await self._maps.get_walking_directions(
                origin=origin, destination=destination
            )
        except Exception as exc:
            logger.error("Maps error: %s", exc)
            await self.session.say(
                "I had trouble getting directions. Let me start local navigation instead.",
                allow_interruptions=False,
            )
            await self._activate_module("navigation")
            return

        if not steps:
            await self.session.say(
                f"I couldn't find a route to {destination}. Please try a different destination.",
                allow_interruptions=False,
            )
            return

        # Switch to navigation state and begin speaking steps
        self._state = AppState.NAVIGATION
        await self._send_cmd("launch_module", module="navigation")
        self._restart_nav_loop()

        # Send route data to Flutter for map display
        await self._send_cmd("maps_route", destination=destination, steps=steps)

        # Speak the first few steps
        total = len(steps)
        await self.session.say(
            f"Route found. {total} step{'s' if total != 1 else ''}. Starting now.",
            allow_interruptions=False,
        )
        for idx, step in enumerate(steps[:3], 1):
            await self.session.say(f"Step {idx}: {step}", allow_interruptions=True)
            await asyncio.sleep(0.3)

    async def _ask_llm(self, prompt: str) -> str:
        """Fire a one-shot LLM query outside the conversation pipeline."""
        try:
            llm_client = _build_llm()
            ctx = agents_llm.ChatContext()
            ctx.append(role="user", text=prompt)
            response_text = ""
            async with llm_client.chat(chat_ctx=ctx) as stream:
                async for chunk in stream:
                    if chunk.choices and chunk.choices[0].delta.content:
                        response_text += chunk.choices[0].delta.content
            return response_text.strip()
        except Exception as exc:
            logger.error("LLM one-shot error: %s", exc)
            return ""

    # ------------------------------------------------------------------
    # Exit confirmation flow
    # ------------------------------------------------------------------

    @staticmethod
    def _has_stop_word(text: str) -> bool:
        # Phrase containment, not word-set intersection — STOP_WORDS has
        # multi-word entries (e.g. "never mind") that a word-set
        # intersection could never match.
        return any(phrase in text for phrase in config.STOP_WORDS)

    async def _ask_exit_confirmation(self) -> None:
        self._prev_state = self._state
        self._state = AppState.CONFIRMING_EXIT
        if self._nav_task and not self._nav_task.done():
            self._nav_task.cancel()
        await self.session.say(
            random.choice(EXIT_CONFIRMATIONS), allow_interruptions=False
        )

    async def _handle_exit_confirmation(self, text: str) -> None:
        if self._is_affirmative(text):
            await self._go_home()
        else:
            self._state = self._prev_state or AppState.HOME
            await self.session.say(
                random.choice(CONTINUE_PHRASES), allow_interruptions=False
            )
            if self._state == AppState.NAVIGATION:
                self._restart_nav_loop()

    # ------------------------------------------------------------------
    # Home
    # ------------------------------------------------------------------

    async def _go_home(self) -> None:
        if self._nav_task and not self._nav_task.done():
            self._nav_task.cancel()
        self._state = AppState.HOME
        self._nav_queue.clear()
        await self._send_cmd("go_home")
        await self.session.say(
            random.choice(EXIT_AFFIRMATIONS), allow_interruptions=False
        )
        await asyncio.sleep(0.3)
        await self._greet(first_time=False)

    async def _greet(self, first_time: bool) -> None:
        pool = FIRST_GREETINGS if first_time else RETURN_HOME_GREETINGS
        await self.session.say(random.choice(pool), allow_interruptions=False)

    # ------------------------------------------------------------------
    # Utilities
    # ------------------------------------------------------------------

    @staticmethod
    def _is_affirmative(text: str) -> bool:
        yes_words = {"yes", "yeah", "yep", "sure", "please", "do", "correct",
                     "again", "more", "repeat", "another", "once more", "yup", "ok", "okay"}
        return bool(set(text.split()) & yes_words) or "yes" in text or "again" in text

    async def _send_cmd(self, command: str, **kwargs) -> None:
        """Publish a JSON command to the Flutter app via data channel."""
        if self._room is None:
            return
        payload = {"event": "agent_command", "command": command, **kwargs}
        try:
            await self._room.local_participant.publish_data(
                json.dumps(payload).encode("utf-8"),
                reliable=True,
            )
        except Exception as exc:
            logger.warning("publish_data failed: %s", exc)


# ---------------------------------------------------------------------------
# LLM factory — reads LLM_PROVIDER from .env
# ---------------------------------------------------------------------------

def _build_llm() -> lk_openai.LLM:
    """Return the configured LLM client (Groq cloud or local Ollama)."""
    provider = os.getenv("LLM_PROVIDER", "groq").lower()
    if provider == "ollama":
        logger.info("LLM: Ollama  model=%s", os.getenv("OLLAMA_MODEL", "llama3.2:3b"))
        return lk_openai.LLM.with_ollama(
            model=os.getenv("OLLAMA_MODEL", "llama3.2:3b"),
            base_url=os.getenv("OLLAMA_BASE_URL", "http://localhost:11434/v1"),
        )
    else:
        model = os.getenv("GROQ_LLM_MODEL", "llama-3.3-70b-versatile")
        logger.info("LLM: Groq cloud  model=%s", model)
        return lk_openai.LLM(
            model=model,
            base_url="https://api.groq.com/openai/v1",
            api_key=os.getenv("GROQ_API_KEY", ""),
        )


# ---------------------------------------------------------------------------
# Entrypoint
# ---------------------------------------------------------------------------

async def entrypoint(ctx: JobContext) -> None:
    """LiveKit worker entry point."""
    await ctx.connect()
    logger.info("Agent connected to room: %s", ctx.room.name)

    agent = NavVisionAgent()
    agent._room = ctx.room

    # Listen for data channel messages from Flutter
    @ctx.room.on("data_received")
    def on_data_received(data_packet: rtc.DataPacket):
        try:
            msg = json.loads(data_packet.data.decode("utf-8"))
            asyncio.ensure_future(agent.handle_flutter_message(msg))
        except Exception as exc:
            logger.error("Data channel parse error: %s", exc)

    # Build AI model components
    stt = lk_openai.STT(
        model="whisper-large-v3-turbo",
        base_url=os.getenv("STT_BASE_URL", "https://api.groq.com/openai/v1"),
        api_key=os.getenv("GROQ_API_KEY", ""),
        language="en",
    )

    llm = _build_llm()

    tts = EdgeTTSPlugin(voice=os.getenv("TTS_VOICE", "en-US-AriaNeural"))

    session = AgentSession(
        vad=silero.VAD.load(),
        stt=stt,
        llm=llm,
        tts=tts,
    )

    await session.start(agent, room=ctx.room)


# ---------------------------------------------------------------------------
# CLI entry
# ---------------------------------------------------------------------------

if __name__ == "__main__":
    cli.run_app(WorkerOptions(entrypoint_fnc=entrypoint))
