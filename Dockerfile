# Base image tag (e.g., ubuntu-26.04 to build on a specific release of cs50/cli)
ARG TAG=latest
FROM cs50/cli:${TAG}

USER root

ARG DEBIAN_FRONTEND=noninteractive

# Remove customized R from cs50/cli
RUN rm -rf /opt/cs50/bin/R

# Install additional Ubuntu packages (the -dev packages are for building the TensorFlow
# runtime's Python below)
RUN apt-get update -qq && apt-get install -y \
    cmake \
    g++ \
    jq \
    libbz2-dev \
    libffi-dev \
    libgdbm-compat-dev `# For _dbm` \
    libgdbm-dev `# For _gdbm` \
    liblzma-dev \
    libmpdec-dev `# For _decimal, rather than the bundled copy that CPython is dropping` \
    libncursesw5-dev \
    libreadline-dev \
    libsqlite3-dev \
    libssl-dev \
    libzstd-dev `# For _zstd` \
    pkg-config \
    tk-dev `# For _tkinter` \
    uuid-dev `# For _uuid` \
    zlib1g-dev

# Dependencies for OpenCV
RUN apt-get install -y libgl1

# The TensorFlow stack lags new Python releases by about a year (tensorflow 2.22.0, the
# first stable release with cp314 wheels, arrived almost fourteen months after 3.14.0),
# and cs50/cli's python3 should not have to wait for it (cs50/cli#254).
#
# Built from source with cs50/cli's configure flags, so TensorFlow checks grade on an
# interpreter built the way cs50/cli built its 3.14. (Ubuntu 26.04's python3.14 package
# stays at 3.14.4 for the life of the release, with security fixes only.) The rpath keeps
# libpython resolving from the prefix without an ld.so.conf entry.
ENV TENSORFLOW_RUNTIME=/opt/tensorflow
ARG TENSORFLOW_PYTHON=3.14.11
RUN cd /tmp && \
    curl --remote-name "https://www.python.org/ftp/python/$TENSORFLOW_PYTHON/Python-$TENSORFLOW_PYTHON.tgz" && \
    tar xzf "Python-$TENSORFLOW_PYTHON.tgz" && \
    rm --force "Python-$TENSORFLOW_PYTHON.tgz" && \
    cd "Python-$TENSORFLOW_PYTHON" && \
    CFLAGS="-Os" LDFLAGS="-Wl,-rpath,${TENSORFLOW_RUNTIME}/lib" ./configure --prefix="$TENSORFLOW_RUNTIME" --disable-test-modules --enable-optimizations --enable-shared --with-lto && \
    make -j "$(nproc)" && \
    make install && \
    cd .. && \
    rm --force --recursive "Python-$TENSORFLOW_PYTHON" && \
    ln --relative --symbolic "$TENSORFLOW_RUNTIME/bin/pip3" "$TENSORFLOW_RUNTIME/bin/pip" && \
    ln --relative --symbolic "$TENSORFLOW_RUNTIME/bin/python3" "$TENSORFLOW_RUNTIME/bin/python" && \
    "$TENSORFLOW_RUNTIME/bin/pip" install --no-cache-dir --upgrade "pip>=26.2.2" `# GHSA-6q48-6c7w-9gw2`

# Install Python packages into both runtimes from the requirements files
COPY dependencies/python/requirements.txt dependencies/python/requirements-tensorflow.txt /tmp/
RUN pip3 install --no-cache-dir -r /tmp/requirements.txt && \
    "$TENSORFLOW_RUNTIME/bin/pip" install --no-cache-dir -r /tmp/requirements.txt -r /tmp/requirements-tensorflow.txt && \
    rm /tmp/requirements.txt /tmp/requirements-tensorflow.txt

# passlib is pinned to 1.7.4 on purpose (see requirements.txt), and its pwd module reads its
# word lists with pkg_resources, which setuptools dropped in 82.0.0, so `import passlib.pwd`
# raised ModuleNotFoundError in both runtimes. The patch switches the two lines involved to
# importlib.resources, as passlib 1.9 has them. The checksum is that of 1.7.4's pwd.py, so
# this step fails when the pin moves; delete it and the patch file then, and keep the smoke
# test. pwd.py is recompiled because pip compiled the unpatched file, and the ubuntu user
# cannot write a new .pyc.
COPY dependencies/python/passlib-pwd.py.patch /tmp/
RUN for python in python3 "$TENSORFLOW_RUNTIME/bin/python3"; do \
        pwd_py="$("$python" -c 'import sysconfig; print(sysconfig.get_path("purelib"))')/passlib/pwd.py" && \
        echo "55e53f3d59194afc173c8e80400f7a723a882b2b93bd7b54a022bb788e5a6fbc  $pwd_py" | sha256sum --check --quiet && \
        patch --fuzz=0 "$pwd_py" < /tmp/passlib-pwd.py.patch && \
        "$python" -m py_compile "$pwd_py" && \
        "$python" -c 'import passlib.pwd; passlib.pwd.genphrase()' || exit 1; \
    done && \
    rm --force /tmp/passlib-pwd.py.patch

# Fail the build, not a check50 job, if the TF stack does not import together.
# Order matters: `tf.keras` is resolved on first use, and loading transformers' TF
# model classes sets TF_USE_LEGACY_KERAS=1 in that process, so tf.keras is checked
# first, as a check50 job that imports tensorflow alone would see it (Keras 3).
RUN "$TENSORFLOW_RUNTIME/bin/python3" -c "\
import sys; assert sys.version_info[:2] == (3, 14), sys.version; \
import tensorflow as tf, tf_keras; \
v = getattr(tf.keras, '__version__', None); \
assert v and v.startswith('3.'), f'tf.keras resolved to {tf.keras.Sequential.__module__} ({v}); expected Keras 3'; \
assert tf_keras.__version__.startswith('2.'), tf_keras.__version__; \
from transformers import TFBertForMaskedLM"

# Install nltk data
RUN python3 -c "import nltk; nltk.download('punkt_tab', download_dir='/usr/share/nltk_data/')"

# Install R and dependencies for tidyverse library
RUN apt-get update -qq && apt-get install -y \
    automake \
    build-essential \
    libhdf5-dev `# For R` \
    liblapack3 `# For R` \
    libpangocairo-1.0-0 `# For R` \
    libtiff6 `# For R` \
    libxt6 `# For R` \
    libssl-dev \
    libxml2-dev \
    libfontconfig1-dev \
    libfreetype6-dev \
    libharfbuzz-dev \
    libfribidi-dev \
    libtool \
    libpng-dev \
    libjpeg-dev \
    libcairo2-dev \
    libtiff-dev \
    libpcre2-dev \
    libcurl4-gnutls-dev \
    libuv1-dev `# For R 'fs' (transitive dep of pkgload, tidyverse, etc.)` \
    r-base

# Install R libraries
RUN R -e "install.packages(c(\
    'desc', \
    'pkgbuild', \
    'pkgload', \
    'praise', \
    'rprojroot', \
    'tidyverse', \
    'waldo'), repos='https://cloud.r-project.org')"

# Pinned R packages required by testthat. Try Archive/ first (stable URL for
# any past version), fall back to src/contrib/ while a pin is the current release.
RUN set -e; cd /tmp; for pkg in \
        brio:1.1.5 \
        diffobj:0.3.10 \
        testthat:3.3.2; do \
      name="${pkg%:*}"; tarball="${name}_${pkg#*:}.tar.gz"; \
      wget -q "https://cloud.r-project.org/src/contrib/Archive/${name}/${tarball}" \
        || wget -q "https://cloud.r-project.org/src/contrib/${tarball}"; \
      tar -xzf "${tarball}"; \
      R CMD INSTALL -l /usr/local/lib/R/site-library "${name}" --no-test-load --no-clean-on-error; \
      rm -rf "${name}" "${tarball}"; \
    done

COPY ./check50-runtime /usr/local/bin/check50-runtime
COPY ./clean-submission.py /
COPY ./docker-entry.sh /
# Explicit modes: COPY keeps the build host's file mode, and the ubuntu user must be
# able to read these scripts, not just execute them, for bash and python3 to run them
RUN chmod 755 /usr/local/bin/check50-runtime /docker-entry.sh && chmod 644 /clean-submission.py

RUN sed -i '/^ubuntu ALL=(ALL) NOPASSWD:ALL$/d' /etc/sudoers

USER ubuntu
ENV PATH="/opt/cs50/bin:/opt/bin:${PATH}"

# Clone checks
ENV CHECK50_PATH="~/.local/share/check50"

# Configure git
RUN git config --global user.name bot50 && \
    git config --global user.email bot@cs50.harvard.edu

ENTRYPOINT [ "/docker-entry.sh" ]
