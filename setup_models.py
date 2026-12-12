"""Install official PaddleOCR mobile inference models for offline processing."""
import shutil
import tarfile
import tempfile
import urllib.request
from pathlib import Path

MODELS = Path(__file__).resolve().parent / "models"
SOURCE = "https://paddle-model-ecology.bj.bcebos.com/paddlex/official_inference_model/paddle3.0.0"

if __name__ == "__main__":
    for component in ("det", "rec"):
        name = f"PP-OCRv5_mobile_{component}"
        target = MODELS / name
        target.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory() as tmp:
            archive = Path(tmp) / "model.tar"
            urllib.request.urlretrieve(f"{SOURCE}/{name}_infer.tar", archive)
            with tarfile.open(archive) as bundle:
                for entry in bundle.getmembers():
                    file = Path(entry.name).name
                    if entry.isfile() and file in {"inference.json", "inference.pdiparams", "inference.yml", "inference.pdmodel"}:
                        with bundle.extractfile(entry) as src, (target / file).open("wb") as dst:
                            shutil.copyfileobj(src, dst)
        print(name, [p.name for p in target.iterdir()])
