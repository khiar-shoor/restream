FROM alpine:3.23

# Install Nginx, the RTMP module, gettext (for envsubst), CA certificates,
# and FFmpeg. FFmpeg is used to republish the local stream to Kick over
# RTMPS (TLS).
RUN apk add --no-cache nginx nginx-mod-rtmp gettext ca-certificates ffmpeg

# Copy our configuration files into the container
COPY nginx.conf /etc/nginx/nginx.conf
COPY start.sh /start.sh
COPY kick.sh /kick.sh
COPY kick-loop.sh /kick-loop.sh
COPY kick-stop.sh /kick-stop.sh

# Make the scripts executable
RUN chmod +x /start.sh /kick.sh /kick-loop.sh /kick-stop.sh

# Expose port 8000 for Runflare
EXPOSE 8000

# Run the startup script
CMD ["/start.sh"]
