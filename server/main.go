package main

import (
	"log"
	"net/http"
)

func main() {
	cfg := loadConfig()

	store, err := openStore(cfg.DBPath)
	if err != nil {
		log.Fatalf("打开数据库失败: %v", err)
	}

	srv := newServer(cfg, store)

	log.Printf("简光.便签服务端启动: 监听 :%s, DEV_MODE=%v, BASE_URL=%s", cfg.Port, cfg.DevMode, cfg.BaseURL)
	if err := http.ListenAndServe(":"+cfg.Port, srv.routes()); err != nil {
		log.Fatalf("服务器退出: %v", err)
	}
}
