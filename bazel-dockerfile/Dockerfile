# Shape E: the image is built from a binary Bazel already compiled, never by running Bazel in Docker.
# Before `docker buildx build`, stage one binary per platform (README.md, "Build"):
#   dist/linux_amd64/server   from bazel build //:server --platforms=//:linux_amd64
#   dist/linux_arm64/server   from bazel build //:server --platforms=//:linux_arm64
# BuildKit sets TARGETARCH per platform of a multi-platform build, so each image copies its own binary.
FROM gcr.io/distroless/static-debian13:nonroot@sha256:8ce6dd87e9823c5b48dcfb2c8604714ccb351ce59607327bcc4957448da279b5
ARG TARGETARCH
COPY --chmod=0755 dist/linux_${TARGETARCH}/server /usr/local/bin/server
USER 65532:65532
EXPOSE 8080
ENTRYPOINT ["/usr/local/bin/server"]
