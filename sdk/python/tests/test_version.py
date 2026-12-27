import tomllib

from scripts import generate
from wardrik import __version__


def test_the_version_is_the_packages() -> None:
    project = tomllib.loads((generate.ROOT / "pyproject.toml").read_text())["project"]
    assert __version__ == project["version"]
