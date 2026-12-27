from collections.abc import Iterator

import pytest

from wardrik import Wardrik

from .server import Fake


@pytest.fixture(autouse=True)
def no_environment(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.delenv("WARDRIK_URL", raising=False)
    monkeypatch.delenv("WARDRIK_TOKEN", raising=False)


@pytest.fixture
def server() -> Iterator[Fake]:
    fake = Fake()
    yield fake
    fake.close()


@pytest.fixture
def wardrik(server: Fake) -> Iterator[Wardrik]:
    with Wardrik(server.url, token="wdk_secret") as client:
        yield client
