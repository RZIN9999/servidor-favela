FROM debian:bookworm-slim
RUN apt-get update && apt-get install -y --no-install-recommends wget unzip ca-certificates libfontconfig1
RUN wget -q https://github.com/godotengine/godot-builds/releases/download/4.8-stable/Godot_v4.8-stable_linux.x86_64.zip \
 && unzip Godot_v4.8-stable_linux.x86_64.zip && mv Godot_v4.8-stable_linux.x86_64 /usr/local/bin/godot
COPY . /app
CMD ["godot", "--headless", "--path", "/app"]
