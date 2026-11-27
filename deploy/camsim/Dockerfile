FROM python:3.11-slim@sha256:61e01f72680f86a5279ad510818ab7b2ee9f049822589d4e34e33e044360356c

RUN apt-get update && apt-get upgrade -y && apt-get install -y --no-install-recommends \
    ffmpeg \
    curl \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app
USER 10001:10001

# Loop synthetic test video to MediaMTX RTSP server with native H.264 encoding for WebRTC compatibility
ENTRYPOINT ["ffmpeg", "-re", "-stream_loop", "-1", "-i", "/data/synthetic_intrusion_640x360.mp4", "-c:v", "libx264", "-preset", "ultrafast", "-tune", "zerolatency", "-pix_fmt", "yuv420p", "-f", "rtsp", "rtsp://mediamtx:8554/bnf_cam_01"]
