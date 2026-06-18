"""
Google Maps helper for NavVision.

Provides async walking directions from a GPS origin to a text destination.
Steps are returned as plain English strings ready for the voice agent to speak.
"""

from __future__ import annotations

import asyncio
import html
import logging
import re
from typing import Optional

import aiohttp

logger = logging.getLogger("navvision.maps")

_GEOCODE_URL = "https://maps.googleapis.com/maps/api/geocode/json"
_DIRECTIONS_URL = "https://maps.googleapis.com/maps/api/directions/json"


def _strip_html(text: str) -> str:
    """Remove HTML tags and decode entities from Google's instruction strings."""
    text = re.sub(r"<[^>]+>", " ", text)
    text = html.unescape(text)
    return re.sub(r"\s+", " ", text).strip()


class MapsHelper:
    """Async wrapper around the Google Maps Directions API."""

    def __init__(self, api_key: str) -> None:
        self._api_key = api_key.strip()

    @property
    def is_configured(self) -> bool:
        return bool(self._api_key)

    async def get_walking_directions(
        self,
        origin: tuple[float, float],
        destination: str,
    ) -> list[str]:
        """
        Return a list of walking instruction strings from origin to destination.

        Args:
            origin: (latitude, longitude) of the user's current position
            destination: Plain-text destination (e.g., "Starbucks on Main St")

        Returns:
            List of step strings like ["Head north on Oak Street for 50 metres",
                                       "Turn left onto Park Avenue", ...]
        """
        if not self.is_configured:
            raise RuntimeError("Google Maps API key not configured.")

        origin_str = f"{origin[0]},{origin[1]}"
        params = {
            "origin": origin_str,
            "destination": destination,
            "mode": "walking",
            "key": self._api_key,
        }

        async with aiohttp.ClientSession() as session:
            async with session.get(_DIRECTIONS_URL, params=params) as resp:
                data = await resp.json()

        status = data.get("status", "")
        if status != "OK":
            logger.error("Directions API returned status: %s", status)
            return []

        routes = data.get("routes", [])
        if not routes:
            return []

        legs = routes[0].get("legs", [])
        if not legs:
            return []

        steps: list[str] = []
        for step in legs[0].get("steps", []):
            instruction = _strip_html(step.get("html_instructions", ""))
            distance = step.get("distance", {}).get("text", "")
            if instruction:
                steps.append(f"{instruction}, {distance}".strip(", "))

        return steps

    async def geocode(self, query: str) -> Optional[tuple[float, float]]:
        """Convert a text query to (lat, lng). Returns None on failure."""
        if not self.is_configured:
            return None
        params = {"address": query, "key": self._api_key}
        async with aiohttp.ClientSession() as session:
            async with session.get(_GEOCODE_URL, params=params) as resp:
                data = await resp.json()
        results = data.get("results", [])
        if not results:
            return None
        loc = results[0]["geometry"]["location"]
        return loc["lat"], loc["lng"]
