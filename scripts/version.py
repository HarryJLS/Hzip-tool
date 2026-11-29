"""Shared application/extension version, overridden for tagged CI builds."""
import os
from pathlib import Path
import re


def app_version():
    value = os.environ.get("APP_VERSION") or (Path(__file__).resolve().parents[1] / "VERSION").read_text().strip()
    value = value.removeprefix("v")
    if not re.fullmatch(r"\d+\.\d+\.\d+", value):
        raise ValueError("APP_VERSION must have the form 1.2.3 (or v1.2.3)")
    return value


def build_version():
    value = os.environ.get("APP_BUILD_NUMBER", "3")
    if not re.fullmatch(r"[1-9]\d*", value):
        raise ValueError("APP_BUILD_NUMBER must be a positive integer")
    return value


if __name__ == "__main__":
    print(app_version())
