"""Immutable room models shared by the independent Lua generation scenarios."""

from functools import cache
from pathlib import Path

FIXTURES = Path(__file__).resolve().parent / "fixtures"


@cache
def model(name):
    return (FIXTURES / name).read_text()
