# The finished CI toolchain, published as ghcr.io/crimson-knight/gemma-ci by
# .github/workflows/image.yml. The build context is this ci/ directory, and
# every file in it decides the image's content digest.
# The pinned Noble base supplies the native linker, APT and Ubuntu keys.
FROM crystallang/crystal:1.21.0@sha256:32b7b908a8c3625ebd629053daf48b6f469deaf74aeb71ad101895096b1665fa

LABEL org.opencontainers.image.source=https://github.com/crimson-knight/gemma

# The release launcher resolves its standard library relative to bin/.
ENV PATH="/opt/crystal-alpha/bin:${PATH}" CRYSTAL=crystal-alpha CRYSTAL_PATH=lib:/opt/crystal-alpha/src
WORKDIR /toolchain
ADD --checksum=sha256:2314219e7529f55a2697886e8f571d3d2a61a85bf0233dc91281e9a8d9e5feb8 \
  https://github.com/crimson-knight/crystal/releases/download/v1.22.3-incremental-12/crystal-alpha-linux-x86_64.tar.gz \
  crystal-alpha.tar.gz
ADD --checksum=sha256:bdac271529cb95434ba75a0ccc6be963703d277c7ba6fecb7b98f63412d851a3 \
  https://github.com/crimson-knight/shards/releases/download/v2025.11.25.15/minecart-linux-x86_64.tar.gz \
  minecart.tar.gz
ADD --checksum=sha256:4bdaa7af446919467f7492ec2f4577feea3828996bee86f883cc7225eaa8fc84 \
  https://github.com/amberframework/amber_cli/releases/download/v2.0.33/amber_cli-linux-x86_64.tar.gz \
  amber_cli.tar.gz
COPY toolchain_packages.lock install_pinned_toolchain.sh ./
RUN sh install_pinned_toolchain.sh

# The runner owns the checkout mounted at /app.
RUN git config --system --add safe.directory /app
WORKDIR /app
