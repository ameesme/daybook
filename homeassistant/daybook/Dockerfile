# The whole app is one static binary; `make dist` puts it next to this file.
FROM scratch
ARG BUILD_ARCH=amd64
COPY daybook-linux-${BUILD_ARCH} /daybook
ENTRYPOINT ["/daybook", "serve", "--ha"]
