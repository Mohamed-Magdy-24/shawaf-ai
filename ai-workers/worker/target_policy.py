"""Camera target policy: accept only the internal guarded relay."""
import ipaddress
import socket
from urllib.parse import urlsplit


def validate_camera_target(raw):
    if any(c in raw for c in ('\r', '\n', '\x00')):
        raise ValueError('control characters prohibited')
    parsed = urlsplit(raw)
    if parsed.scheme != 'rtsp' or not parsed.hostname or parsed.fragment or parsed.username or parsed.password:
        raise ValueError('valid RTSP target required')
    if parsed.hostname.lower() == 'metadata.google.internal':
        raise ValueError('metadata target prohibited')
    import os
    if parsed.hostname not in (os.environ.get('RTSP_GUARD_HOST', 'edged'), '127.0.0.1') or parsed.port != int(os.environ.get('RTSP_GUARD_PORT', '58556')):
        raise ValueError('worker accepts only the guarded internal RTSP relay')
    addresses = socket.getaddrinfo(parsed.hostname, parsed.port or 554, type=socket.SOCK_STREAM)
    if not addresses:
        raise ValueError('camera host did not resolve')
    for info in addresses:
        address = ipaddress.ip_address(info[4][0])
        if address.is_unspecified or address.is_multicast or address.is_link_local or address in ipaddress.ip_network('fd00::/8'):
            raise ValueError('prohibited camera target')
    return parsed
