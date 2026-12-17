// merchant-sim is a loopback-only Sandbox integration client.
package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"time"
)

type client struct {
	base  string
	token string
	http  *http.Client
}

func (c client) call(ctx context.Context, method, path, key string, payload any, out any) error {
	var body io.Reader
	if payload != nil {
		data, err := json.Marshal(payload)
		if err != nil {
			return err
		}
		body = bytes.NewReader(data)
	}
	req, err := http.NewRequestWithContext(ctx, method, c.base+"/v1/merchant/"+path, body)
	if err != nil {
		return err
	}
	req.Header.Set("Authorization", "Bearer "+c.token)
	if payload != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	if key != "" {
		req.Header.Set("Idempotency-Key", key)
	}
	response, err := c.http.Do(req)
	if err != nil {
		return errors.New("merchant API unreachable")
	}
	defer response.Body.Close()
	data, err := io.ReadAll(io.LimitReader(response.Body, 65537))
	if err != nil || len(data) > 65536 {
		return errors.New("invalid merchant API response")
	}
	if response.StatusCode < 200 || response.StatusCode >= 300 {
		var failure struct {
			Error struct {
				Code string `json:"code"`
			} `json:"error"`
		}
		_ = json.Unmarshal(data, &failure)
		return fmt.Errorf("merchant API returned %d (%s)", response.StatusCode, failure.Error.Code)
	}
	return json.Unmarshal(data, out)
}

func run(args []string) error {
	origin := os.Getenv("FWD_MERCHANT_ORIGIN")
	if origin == "" {
		origin = "http://localhost:8080"
	}
	base, err := url.Parse(origin)
	if err != nil || (base.Scheme != "http" && base.Scheme != "https") || base.User != nil ||
		(base.Hostname() != "localhost" && base.Hostname() != "127.0.0.1" && base.Hostname() != "::1") ||
		origin != base.Scheme+"://"+base.Host {
		return errors.New("merchant simulator requires a loopback origin")
	}
	token := os.Getenv("FWD_MERCHANT_KEY")
	if token == "" {
		return errors.New("set FWD_MERCHANT_KEY in the simulator process environment")
	}
	c := client{origin, token, &http.Client{Timeout: 8 * time.Second, Transport: &http.Transport{},
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}}
	ctx, cancel := context.WithTimeout(context.Background(), 12*time.Second)
	defer cancel()
	var out json.RawMessage
	switch {
	case len(args) == 4 && args[0] == "order":
		err = c.call(ctx, http.MethodPost, "orders", "order-"+args[1], map[string]string{
			"operationId": "order-" + args[1], "orderKey": args[1], "currency": args[2], "amount": args[3],
		}, &out)
	case len(args) == 2 && args[0] == "capture":
		var auth struct {
			ID string `json:"authorizationId"`
		}
		err = c.call(ctx, http.MethodGet, "authorization?orderId="+url.QueryEscape(args[1]), "", nil, &auth)
		if err == nil {
			err = c.call(ctx, http.MethodPost, "redemptions", "capture-"+args[1], map[string]string{
				"operationId": "capture-" + args[1], "orderId": args[1], "authorizationId": auth.ID,
			}, &out)
		} else {
			err = c.call(ctx, http.MethodGet, "operations/"+url.PathEscape("capture-"+args[1]), "", nil, &out)
		}
	case len(args) == 1 && args[0] == "treasury":
		err = c.call(ctx, http.MethodGet, "treasury", "", nil, &out)
	case len(args) == 2 && args[0] == "receipt":
		err = c.call(ctx, http.MethodGet, "transactions/"+url.PathEscape(args[1]), "", nil, &out)
	default:
		return errors.New("usage: merchant-sim order ORDER_KEY USD|EUR AMOUNT | capture ORDER_ID | treasury | receipt REFERENCE")
	}
	if err != nil {
		return err
	}
	return json.NewEncoder(os.Stdout).Encode(out)
}

func main() {
	if err := run(os.Args[1:]); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
