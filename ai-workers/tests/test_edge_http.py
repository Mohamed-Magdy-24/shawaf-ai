import pytest
from worker.edge_http import http_get, http_post


@pytest.mark.parametrize("url", ["file:///etc/passwd", "ftp://x/y", "gopher://x", "//x/y", "/etc/passwd"])
def test_only_http_urls_are_allowed(url):
    with pytest.raises(ValueError):
        http_get(url, "t")
    with pytest.raises(ValueError):
        http_post(url, "t", {})
