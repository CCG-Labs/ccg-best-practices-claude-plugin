"""The whole of the bare fixture: one Python file, so detect_stacks reports
`python`, and nothing else at all — no pyproject.toml, no lockfile, no
workflow, no pre-commit config."""


def main() -> None:
    print("hello")
