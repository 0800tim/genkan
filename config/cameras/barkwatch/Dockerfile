# genkan-barkwatch: the camera hub's bark listener (barkwatch.py). Built and
# started by bin/genkan-cameras only when a camera has bark alerts on.
# No apt packages: PyAV brings the few ffmpeg libraries it needs (about 100 MB
# against 470 for Debian's ffmpeg), and the model is fetched with Python.
FROM python:3.12.8-slim-bookworm
RUN pip install --no-cache-dir ai-edge-litert==2.1.5 "numpy<3" pg8000==1.31.2 av==13.1.0
# YAMNet, Google's open sound classifier (Apache 2.0), the TF Lite build with
# its label list inside. Fetched at build time and checked, so a changed or
# swapped file fails the build instead of quietly classifying something else.
ARG YAMNET_URL=https://storage.googleapis.com/download.tensorflow.org/models/tflite/task_library/audio_classification/android/lite-model_yamnet_classification_tflite_1.tflite
ARG YAMNET_SHA256=10c95ea3eb9a7bb4cb8bddf6feb023250381008177ac162ce169694d05c317de
RUN mkdir -p /app && python3 -c "import hashlib,sys,urllib.request; d=urllib.request.urlopen(sys.argv[1],timeout=60).read(); h=hashlib.sha256(d).hexdigest(); assert h==sys.argv[2], 'YAMNet checksum '+h; open('/app/yamnet.tflite','wb').write(d)" "$YAMNET_URL" "$YAMNET_SHA256"
COPY barkwatch.py /app/barkwatch.py
USER nobody
ENTRYPOINT ["python3", "/app/barkwatch.py"]
