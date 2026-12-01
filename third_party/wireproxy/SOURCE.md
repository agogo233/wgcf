# wireproxy 源码来源

本目录内代码为上游项目 [windtf/wireproxy](https://github.com/windtf/wireproxy)
的源码副本，仅保留构建所需的文件（根目录 `*.go`、`cmd/wireproxy/main.go`、
`go.mod`、`go.sum`、`LICENSE`），未包含其 CI、Dockerfile、systemd 单元、
assets 等非构建文件。

- 上游仓库：https://github.com/windtf/wireproxy
- 锁定版本：tag `v1.1.3`
- 对应 commit：`31a9a34498267d7fb8aeff05aba79d929b15eb39`
- 许可证：ISC（见同目录 `LICENSE`）

> 说明：上游 `main.go` 中 `var version = "1.0.8-dev"` 为上游自身硬编码，
> 与 tag `v1.1.3` 不一致（属上游遗留，非本次改动引入）；镜像内
> `wireproxy -v` 仍会输出该字符串。

## 构建方式

镜像内的 `wireproxy` 由本目录本地构建，不再从上游在线拉取。
以下为构建示意，实际 `Dockerfile` 的 `wireproxy-builder` stage 还包含
`GOPROXY` 环境变量与 `apk add git` 等步骤：

```dockerfile
FROM golang:1.27.0-alpine AS wireproxy-builder
WORKDIR /wp
COPY third_party/wireproxy/ ./
RUN CGO_ENABLED=0 go build -o /out/wireproxy ./cmd/wireproxy
```

其第三方依赖（如 `golang.zx2c4.com/wireguard`、`gvisor.dev/gvisor`、
`github.com/landlock-lsm/go-landlock` 等）按 `go.mod` / `go.sum` 经 GOPROXY
下载，未随本目录 vendor。

## 更新上游版本

需要升级时，重新拉取对应版本并同步覆盖本目录，仅保留上述构建所需文件，
然后确认镜像构建通过：

```bash
git clone --depth 1 --branch <新 tag> https://github.com/windtf/wireproxy.git /tmp/wireproxy-upstream
# 覆盖复制所需文件，删除本目录中上游已移除的文件
```

更新后请同步修改本文件的「锁定版本」与「对应 commit」。
