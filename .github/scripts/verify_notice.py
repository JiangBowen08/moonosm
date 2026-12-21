"""Check redistribution notices offline against the pinned GitHub Docs LICENSE-CODE."""
from hashlib import sha256
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
WORKFLOW = ROOT / ".github/workflows/copilot-setup-steps.yml"
# github/docs at 92b5c4d58ad626ce9babb7aef4e37f687f76f1ca, LICENSE-CODE (LF, including final newline).
EXPECTED = "938cb3c100a34b9a1965b69cfe4b82287074e4fe1b9fbacaddaf23f57fd5698a"


def main():
    attribution = (ROOT / "THIRD_PARTY.md").read_text(encoding="utf-8")
    notice = attribution.partition("```text\n")[2].partition("\n```")[0]
    if sha256((notice + "\n").encode()).hexdigest() != EXPECTED:
        raise SystemExit("THIRD_PARTY.md: GitHub Docs MIT notice missing or changed")
    header = WORKFLOW.read_text(encoding="utf-8").split("\nname:", 1)[0]
    comments = "\n".join("# " + line if line else "#" for line in notice.splitlines())
    if "\n" + comments + "\n" not in "\n" + header + "\n":
        raise SystemExit(f"{WORKFLOW.name}: keep the complete GitHub copyright and MIT notice")
    print("GitHub Docs MIT notice matches in the workflow and THIRD_PARTY.md")


if __name__ == "__main__":
    main()
