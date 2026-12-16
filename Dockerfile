FROM fedora:45

RUN dnf install -y \
    git wget rsync zip unzip \
    e2fsprogs dosfstools mtools util-linux \
    python3 tar xz \
    dracut grub2-tools grub2-efi-aa64 grub2-efi-aa64-modules \
    shim-aa64 efibootmgr \
    android-tools \
    && dnf clean all

COPY katsu/modules/ports/lapis/terra45.asc /etc/pki/rpm-gpg/lapis-terra45.asc
RUN dnf install -y \
    --setopt=terra.gpgcheck=1 --setopt=terra.repo_gpgcheck=1 \
    --setopt=terra.gpgkey=file:///etc/pki/rpm-gpg/lapis-terra45.asc \
    --repofrompath 'terra,https://repos.fyralabs.com/terra45' \
    terra-release terra-gpg-keys && \
    dnf install -y katsu && \
    dnf clean all

WORKDIR /build

COPY . /build/

RUN chmod +x scripts/*.sh katsu/modules/ports/lapis/*.sh

ENTRYPOINT ["/build/scripts/ci-build.sh"]
