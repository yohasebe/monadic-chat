FROM docker.io/library/python:3.12-slim-bookworm
# Default needed: the CI publish workflow builds without build-args, and
# the project label drives label-filtered cleanup (remove_project_dangling_images).
ARG PROJECT_TAG=monadic-chat
LABEL project=$PROJECT_TAG

# Install uv - fast Python package installer (pinned for reproducibility)
COPY --from=ghcr.io/astral-sh/uv:0.9.18 /uv /usr/local/bin/uv

# Configure uv to use system Python and optimize for Docker
ENV UV_SYSTEM_PYTHON=1
ENV UV_COMPILE_BYTECODE=1
ENV UV_LINK_MODE=copy

# Optional feature toggles (defaults are lean)
ARG INSTALL_LATEX=false
ARG PYOPT_NLTK=false
ARG PYOPT_SPACY=false
ARG PYOPT_GENSIM=false
ARG PYOPT_LIBROSA=false
ARG PYOPT_MEDIAPIPE=false
ARG PYOPT_TRANSFORMERS=false
ARG PYOPT_PLOTLY_STATIC=false
ARG PYOPT_JUPYTERLAB=false
ARG IMGOPT_IMAGEMAGICK=false

# Base OS packages (lean by default)
RUN apt-get update && \
    apt-get install -y --no-install-recommends \
      build-essential wget curl git gnupg \
      python3-dev graphviz libgraphviz-dev pkg-config \
      libxml2-dev libxslt-dev \
      pandoc ffmpeg fonts-noto-cjk fonts-ipafont \
    && fc-cache -fv && apt-get autoremove -y && apt-get clean && rm -rf /var/lib/apt/lists/*

# Layer-order contract: ALL unconditional (heavy) layers come before the
# first option-conditional layer, so the prebuilt default image
# (ghcr.io/yohasebe/monadic-python, built with every option false) is a
# layer-cache prefix of every custom build — `--cache-from` then reuses
# the apt + pip base from the pulled image and a custom build only pays
# for its enabled options. Do not insert conditional RUNs above this
# point or unconditional heavy RUNs below it.

# Install base Python packages (pinned to compatible versions for reproducibility)
# Versions captured 2026-02-07; update periodically for security fixes
RUN uv pip install --no-cache \
      setuptools~=80.9 wheel~=0.45 \
      ipykernel~=7.4 nbclient~=0.11 nbformat~=5.11 ipywidgets~=8.1 plotly~=6.5 \
      numpy~=1.26 pandas~=2.3 statsmodels~=0.14 \
      scikit-learn~=1.5 \
      matplotlib~=3.10 seaborn~=0.13 sympy~=1.14 \
      pdfplumber~=0.11 pypdfium2~=5.7 \
      selenium~=4.39 html2text~=2025.4 \
      openpyxl~=3.1 python-docx~=1.2 python-pptx~=1.0 \
      requests~=2.32 beautifulsoup4~=4.14 \
      lxml~=6.0 pygraphviz~=1.14 graphviz~=0.21 pydotplus~=2.0 networkx~=3.6 pyvis~=0.3 \
      svgwrite~=1.4 cairosvg~=2.8 tinycss~=0.4 cssselect~=1.3 pygal~=3.1 \
      pyecharts~=2.0 pyecharts-snapshot~=0.2 \
      opencv-python~=4.11
# extract_frames.py extracts audio with the system ffmpeg (installed via apt
# above). midiutil and pretty_midi are in the optional librosa group below;
# only the Music Lab pipeline uses them.

# Speech detection for the timed transcript of video and audio
# (scripts/converters/speech_segments.py): Silero VAD (MIT) on the CPU
# runtime of onnxruntime. The model file is pinned by release tag and hash.
RUN uv pip install --no-cache onnxruntime==1.31.0 && \
    mkdir -p /monadic/models && \
    curl -fsSL --retry 5 -o /monadic/models/silero_vad.onnx \
      https://raw.githubusercontent.com/snakers4/silero-vad/v6.2.3/src/silero_vad/data/silero_vad.onnx && \
    echo "1a153a22f4509e292a94e67d6f9b85e8deb25b4988682b7e174c65279d8788e3  /monadic/models/silero_vad.onnx" | sha256sum -c -
COPY licenses/silero-vad-LICENSE /monadic/models/silero_vad.LICENSE

# Optional: ImageMagick (convert/mogrify)
RUN if [ "$IMGOPT_IMAGEMAGICK" = "true" ]; then \
      apt-get update && apt-get install -y --no-install-recommends imagemagick && \
      apt-get clean && rm -rf /var/lib/apt/lists/*; \
    fi

# Optional: LaTeX minimal set for Concept Visualizer / Syntax Tree
RUN if [ "$INSTALL_LATEX" = "true" ]; then \
      apt-get update && apt-get install -y --no-install-recommends \
        texlive-xetex texlive-luatex texlive-latex-base texlive-latex-recommended \
        texlive-latex-extra texlive-pictures \
        texlive-fonts-recommended texlive-fonts-extra texlive-plain-generic \
        texlive-lang-cjk latex-cjk-all texlive-lang-japanese \
        texlive-science texlive-pstricks \
        latexmk ghostscript dvisvgm pdf2svg && \
      fc-cache -fv && apt-get autoremove -y && apt-get clean && rm -rf /var/lib/apt/lists/*; \
    fi

# Optional Python libs (each in its own layer for cache efficiency)
RUN if [ "$PYOPT_NLTK" = "true" ]; then uv pip install --no-cache nltk || true; else echo "skip nltk"; fi
RUN if [ "$PYOPT_SPACY" = "true" ]; then uv pip install --no-cache spacy~=3.7.5 || true; else echo "skip spacy"; fi
RUN if [ "$PYOPT_GENSIM" = "true" ]; then uv pip install --no-cache gensim || true; else echo "skip gensim"; fi
RUN if [ "$PYOPT_LIBROSA" = "true" ]; then \
      uv pip install --no-cache librosa soundfile midiutil pretty_midi && \
      uv pip install --no-cache Cython numpy && \
      uv pip install --no-cache --no-build-isolation madmom \
      || echo "madmom build failed; librosa-only mode"; \
    else echo "skip librosa+madmom"; fi
RUN if [ "$PYOPT_MEDIAPIPE" = "true" ]; then uv pip install --no-cache mediapipe || echo 'mediapipe wheel not available; skipped'; else echo "skip mediapipe"; fi
RUN if [ "$PYOPT_TRANSFORMERS" = "true" ]; then uv pip install --no-cache transformers accelerate || true; else echo "skip transformers"; fi
# Static images of Plotly charts: kaleido draws them with Debian's Chromium.
RUN if [ "$PYOPT_PLOTLY_STATIC" = "true" ]; then \
      apt-get update && apt-get install -y --no-install-recommends chromium && \
      apt-get clean && rm -rf /var/lib/apt/lists/* && \
      uv pip install --no-cache "kaleido>=1,<2"; \
    else echo "skip plotly static images"; fi
RUN if [ "$PYOPT_JUPYTERLAB" = "true" ]; then uv pip install --no-cache jupyterlab~=4.6; else echo "skip jupyterlab"; fi

# Set up JupyterLab user settings
RUN mkdir -p /root/.jupyter/lab/user-settings
COPY @jupyterlab /root/.jupyter/lab/user-settings/@jupyterlab

# Set up Matplotlib configuration
ENV MPLCONFIGDIR=/root/.config/matplotlib
RUN mkdir -p /root/.config/matplotlib
COPY matplotlibrc /root/.config/matplotlib/matplotlibrc

# IPython settings for the notebooks' kernels (a Plotly chart is saved with
# a PNG beside it when kaleido is installed)
COPY ipython_startup /root/.ipython/profile_default/startup

# Copy scripts and set permissions
COPY scripts /monadic/scripts
RUN find /monadic/scripts -type f \( -name "*.sh" -o -name "*.py" \) -exec chmod +x {} \;
RUN mkdir -p /monadic/data/scripts

# Set environment variables (visible to LLM)
# The user's scripts in the shared folder come last: code a model runs can
# write there, and must not stand in for python3, bash and the like.
ENV PATH="/monadic/scripts:/monadic/scripts/utilities:/monadic/scripts/cli_tools:/monadic/scripts/converters:/monadic/scripts/music:${PATH}:/monadic/data/scripts"
ENV FONT_PATH=/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc
ENV PIP_ROOT_USER_ACTION=ignore

# Create symbolic link for data directory
RUN ln -s /monadic/data /data

# ~/monadic/config/pysetup.sh runs last, so what it installs is in the image.
# It comes in as a build secret: the script is not left in any layer, the
# image or the build context. PYSETUP_SHA (its hash) reruns this step when
# the script changes; builds without the secret (CI) skip it.
ARG PYSETUP_SHA=none
RUN --mount=type=secret,id=pysetup,required=false \
    if [ -s /run/secrets/pysetup ]; then bash /run/secrets/pysetup; fi

COPY Dockerfile /monadic/Dockerfile
