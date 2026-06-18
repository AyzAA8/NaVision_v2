"""NavVision agent configuration constants."""

# ---------------------------------------------------------------------------
# Navigation text debouncing
# ---------------------------------------------------------------------------

# Seconds of silence between navigation direction announcements
NAV_DEBOUNCE_SECS: float = 1.0

# Distance threshold (metres) below which pipeline marks an object as danger
CLOSE_OBJECT_THRESHOLD: float = 1.5

# ---------------------------------------------------------------------------
# Intent keyword lists (all lowercase)
# ---------------------------------------------------------------------------

STOP_WORDS: set[str] = {
    "stop", "cancel", "end", "quit", "exit", "halt", "pause", "close",
    "back", "home", "return", "never mind", "nevermind", "abort",
}

NAV_KEYWORDS: list[str] = [
    "navigat", "navigation", "direct", "direction", "guide",
    "walk", "find my way", "help me walk", "take me", "get me there",
]

SCENE_KEYWORDS: list[str] = [
    "scene", "around", "describe", "see", "look", "surroundings",
    "what's here", "environment", "what do you see", "what is around",
]

OCR_KEYWORDS: list[str] = [
    "read", "text", "sign", "label", "document", "words",
    "letter", "ocr", "what does it say", "what's written",
]

MAPS_KEYWORDS: list[str] = [
    "go to", "take me to", "navigate to", "directions to",
    "get to", "find", "where is", "how do i get to", "route to",
]
