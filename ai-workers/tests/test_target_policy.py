import pytest
from worker.target_policy import validate_camera_target
from worker.config import scrub_credentials
@pytest.mark.parametrize('target',['rtsp://169.254.169.254/x','rtsp://0.0.0.0/x','rtsp://224.0.0.1/x','rtsp://[fe80::1]/x','rtsp://[fd00::1]/x','http://127.0.0.1/x','file:///etc/passwd','rtsp://127.0.0.1/x\r\nfoo'])
def test_denied_targets(target):
    with pytest.raises(ValueError):validate_camera_target(target)
def test_relay_only():
    validate_camera_target('rtsp://127.0.0.1:58556/token/live')
    with pytest.raises(ValueError):validate_camera_target('rtsp://192.168.1.50:554/live')
def test_userinfo_and_query_scrubbed():
    result=scrub_credentials('bad rtsp://operator:secret@127.0.0.1/live?token=private&channel=1 failed')
    assert all(s not in result for s in ('operator','secret','private'))
