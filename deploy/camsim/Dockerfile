FROM python:3.11-slim@sha256:07d4824036af339fa1b6ef769cc99d9c10a141769538b52b3b597c84f7a7b535

RUN apt-get update && apt-get install -y --no-install-recommends \
    ffmpeg \
    curl \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app

# Loop synthetic test video to MediaMTX RTSP server with native H.264 encoding for WebRTC compatibility
ENTRYPOINT ["ffmpeg", "-re", "-stream_loop", "-1", "-i", "/data/synthetic_intrusion_640x360.mp4", "-c:v", "libx264", "-preset", "ultrafast", "-tune", "zerolatency", "-pix_fmt", "yuv420p", "-f", "rtsp", "rtsp://mediamtx:8554/bnf_cam_01"]
