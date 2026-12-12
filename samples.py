"""Load the same example bills in the desktop and mobile workspaces."""
from functools import lru_cache
from pathlib import Path

SAMPLE_DIR = Path(__file__).resolve().parent / "mobile" / "assets" / "samples"


@lru_cache(maxsize=1)
def samples():
    return [
        ("示例-办公采购.pdf", "application/pdf", (SAMPLE_DIR / "office.pdf").read_bytes()),
        ("示例-运输服务.png", "image/png", (SAMPLE_DIR / "freight.png").read_bytes()),
    ]
