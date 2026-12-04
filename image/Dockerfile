FROM nvidia/cuda:12.8.1-devel-ubuntu24.04
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update -qq && apt-get install -y -qq curl ca-certificates python3-venv python3-pip pciutils libjpeg-dev zlib1g-dev && rm -rf /var/lib/apt/lists/*
COPY onstart.sh /onstart.sh
RUN chmod +x /onstart.sh
CMD ["/bin/bash"]
