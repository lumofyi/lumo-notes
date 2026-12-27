# 多阶段构建:第一阶段用完整的 Go 镜像编译,第二阶段只把编译好的二进制
# 拷进一个很小的运行时镜像——最终镜像里没有 Go 工具链、没有源码,体积小、攻击面也小。

FROM golang:1.26-alpine AS builder
WORKDIR /src

# 先只拷 go.mod/go.sum 再下载依赖,这样改业务代码时 Docker 能命中依赖层的缓存,
# 不用每次都重新下载全部依赖。
COPY go.mod go.sum ./
# 服务器在国内,直连 proxy.golang.org 经常超时,换成国内镜像源。
ENV GOPROXY=https://goproxy.cn,direct
RUN go mod download

COPY . .
# CGO_ENABLED=0 编译出静态二进制,不依赖运行时镜像里有没有对应的动态库。
RUN CGO_ENABLED=0 GOOS=linux go build -o /out/lumo-notes-server .

FROM alpine:3.20
# 阿里云短信接口是 HTTPS,需要 CA 证书才能验证对方证书链;alpine 默认没带。
RUN apk add --no-cache ca-certificates
WORKDIR /app
COPY --from=builder /out/lumo-notes-server .

EXPOSE 8080
# 数据库文件路径和 docker-compose.yml 里的 volume 挂载点保持一致。
ENV DB_PATH=/data/data.db
VOLUME ["/data"]

ENTRYPOINT ["./lumo-notes-server"]
