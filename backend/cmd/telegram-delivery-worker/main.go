// Sends opt-in, generic Telegram notifications. Never logs tokens or chat IDs.
package main

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"log"
	"net/http"
	"os"
	"os/signal"
	"regexp"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/arashdm2020/FWD/backend/internal/dbrole"
	"github.com/arashdm2020/FWD/backend/internal/productionworker"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
)

func secret(path string) (string, bool) {
	info, err := os.Lstat(path)
	if err != nil || !info.Mode().IsRegular() || info.Mode().Perm()&0077 != 0 {
		return "", false
	}
	f, err := os.Open(path)
	if err != nil {
		return "", false
	}
	defer f.Close()
	opened, err := f.Stat()
	if err != nil || !os.SameFile(info, opened) || opened.Mode().Perm()&0077 != 0 {
		return "", false
	}
	b, err := io.ReadAll(io.LimitReader(f, 4097))
	defer clear(b)
	if err != nil || len(b) > 4096 {
		return "", false
	}
	s := strings.TrimSpace(string(b))
	return s, s != ""
}

type outcome struct {
	sent, permanent bool
	delay           int
}

func send(ctx context.Context, client *http.Client, token, chat, origin string) outcome {
	result := outcome{delay: 30}
	body, _ := json.Marshal(map[string]any{"chat_id": chat, "text": "You have a new FWD notification.",
		"reply_markup": map[string]any{"inline_keyboard": [][]any{{map[string]any{"text": "Open FWD Wallet", "web_app": map[string]string{"url": origin + "/production/"}}}}}})
	req, err := http.NewRequestWithContext(ctx, "POST", "https://api.telegram.org/bot"+token+"/sendMessage", bytes.NewReader(body))
	if err != nil {
		return result
	}
	req.Header.Set("Content-Type", "application/json")
	resp, err := client.Do(req)
	if err != nil {
		return result
	}
	defer resp.Body.Close()
	var reply struct {
		OK         bool `json:"ok"`
		Parameters struct {
			RetryAfter int `json:"retry_after"`
		} `json:"parameters"`
	}
	if json.NewDecoder(io.LimitReader(resp.Body, 65536)).Decode(&reply) != nil {
		return result
	}
	if resp.StatusCode == 200 && reply.OK {
		result.sent = true
		return result
	}
	if resp.StatusCode == 400 || resp.StatusCode == 403 {
		result.permanent = true
	}
	if resp.StatusCode == 429 && reply.Parameters.RetryAfter > 0 {
		result.delay = min(reply.Parameters.RetryAfter, 3600)
	}
	return result
}
func main() {
	if os.Getenv("FWD_TELEGRAM_DELIVERY_ENABLED") != "true" {
		log.Print("telegram delivery disabled")
		return
	}
	token, ok := secret(os.Getenv("FWD_TELEGRAM_BOT_TOKEN_FILE"))
	if !ok || !regexp.MustCompile(`^[0-9]{5,16}:[A-Za-z0-9_-]{20,100}$`).MatchString(token) {
		log.Print("telegram configuration unavailable")
		os.Exit(1)
	}
	dsn, ok := secret(os.Getenv("FWD_TELEGRAM_DELIVERY_DATABASE_URL_FILE"))
	if !ok {
		log.Print("telegram database secret unavailable")
		os.Exit(1)
	}
	origin := os.Getenv("FWD_ORIGIN")
	if origin != "https://fwd.foxwd.tech" {
		log.Print("telegram origin rejected")
		os.Exit(1)
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	ctx, end, err := productionworker.Authorize(ctx)
	if err != nil {
		log.Print("worker release authorization rejected")
		os.Exit(1)
	}
	defer end()
	cfg, err := pgxpool.ParseConfig(dsn)
	if err != nil {
		log.Print("telegram database configuration rejected")
		os.Exit(1)
	}
	cfg.MaxConns = 2
	cfg.AfterConnect = func(ctx context.Context, c *pgx.Conn) error {
		if _, err := c.Exec(ctx, "SET ROLE fwd_telegram_delivery_worker"); err != nil {
			return dbrole.ErrUnsafe
		}
		return dbrole.Validate(ctx, c, "fwd_telegram_delivery_worker")
	}
	db, err := pgxpool.NewWithConfig(ctx, cfg)
	if err != nil {
		log.Print("telegram database unavailable")
		os.Exit(1)
	}
	defer db.Close()
	client := &http.Client{Timeout: 15 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	for ctx.Err() == nil {
		var raw []byte
		call, cancel := context.WithTimeout(ctx, 10*time.Second)
		err = db.QueryRow(call, "SELECT public.lease_production_telegram_delivery()").Scan(&raw)
		cancel()
		if err == nil && len(raw) > 0 && string(raw) != "null" {
			var job struct {
				Lease   string `json:"lease"`
				Chat    string `json:"chatId"`
				Skipped bool   `json:"skipped"`
			}
			if json.Unmarshal(raw, &job) == nil && job.Skipped {
				continue
			}
			if job.Lease != "" {
				id, e := strconv.ParseInt(job.Chat, 10, 64)
				result := outcome{permanent: true, delay: 30}
				if e == nil && id > 0 {
					result = send(ctx, client, token, job.Chat, origin)
				}
				call, cancel = context.WithTimeout(ctx, 10*time.Second)
				_, err = db.Exec(call, "SELECT public.finish_production_telegram_delivery($1::uuid,$2,$3,$4)", job.Lease, result.sent, result.permanent, result.delay)
				cancel()
				if err != nil {
					log.Print("telegram delivery acknowledgement failed")
				}
				continue
			}
		} else if err != nil {
			log.Print("telegram delivery queue unavailable")
		}
		select {
		case <-ctx.Done():
		case <-time.After(2 * time.Second):
		}
	}
}
