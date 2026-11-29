FROM golang:1.27.0-alpine AS wgcf-builder

ARG GOPROXY=https://goproxy.cn,direct
ENV GOPROXY=${GOPROXY}

WORKDIR /src
COPY go.mod go.sum ./
RUN apk add --no-cache git && \
    go mod download
COPY . .
RUN CGO_ENABLED=0 go build -ldflags="-s -w" -o /out/wgcf

FROM golang:1.27.0-alpine AS wireproxy-builder

ARG GOPROXY=https://goproxy.cn,direct
ARG WIREPROXY_VERSION=latest
ENV GOPROXY=${GOPROXY} \
    GOTOOLCHAIN=auto
RUN apk add --no-cache git && \
    CGO_ENABLED=0 go install "github.com/windtf/wireproxy/cmd/wireproxy@${WIREPROXY_VERSION}"

FROM alpine:3.24.2

RUN apk add --no-cache ca-certificates tzdata su-exec shadow && \
    addgroup -S wgcf && adduser -S -G wgcf wgcf && \
    mkdir -p /data && chown wgcf:wgcf /data

COPY --from=wgcf-builder /out/wgcf /usr/local/bin/wgcf
COPY --from=wireproxy-builder /go/bin/wireproxy /usr/local/bin/wireproxy
COPY docker/entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh

EXPOSE 25344 25345

ENTRYPOINT ["/entrypoint.sh"]
