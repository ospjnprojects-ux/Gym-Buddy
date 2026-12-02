# GymBuddy Python server in a container (OPTION B for the Jetson Nano; option A is the native venv).
# Why a container: JetPack 4.x is Ubuntu 18.04, which has no Python 3.11 package. This image brings
# its own Python 3.11 (Debian 11 "bullseye", arm64). Bullseye (glibc 2.31) is chosen on purpose:
# newer images (bookworm, glibc 2.36) use the clone3 system call, which the older Docker/seccomp
# shipped with JetPack 4.x can refuse ("can't start new thread").
#
# Build ON the Jetson, from the repo root (the root .dockerignore keeps the context to server/ only):
#   sudo docker build -t gymbuddy-server:local -f deploy/jetson/docker/Dockerfile .
# Run: see deploy/jetson/docker/gymbuddy-docker.service.example (systemd runs the container).
FROM python:3.11-slim-bullseye

ENV PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    PIP_NO_CACHE_DIR=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1 \
    GYMBUDDY_PORT=8000 \
    GYMBUDDY_BIND=0.0.0.0 \
    GYMBUDDY_DATA=/var/lib/gymbuddy/data \
    GYMBUDDY_DB=/var/lib/gymbuddy/data/gymbuddy.db

# Same numeric ids as the host's gymbuddy user are passed at run time (--user), so the data folder
# on the host keeps one owner. This user only exists so the image never runs as root by default.
RUN groupadd --system gymbuddy && useradd --system --gid gymbuddy --home-dir /var/lib/gymbuddy \
        --shell /usr/sbin/nologin gymbuddy

WORKDIR /app/server
COPY server/requirements.txt /app/server/requirements.txt
RUN pip install -r /app/server/requirements.txt
COPY server/ /app/server/
RUN rm -rf /app/server/data && python -m compileall -q /app/server

USER gymbuddy
EXPOSE 8000
# The shell form expands the env variables at start.
CMD ["sh", "-c", "exec python -m uvicorn main:app --host \"$GYMBUDDY_BIND\" --port \"$GYMBUDDY_PORT\""]
