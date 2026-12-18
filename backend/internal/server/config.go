package server

import (
	"errors"
	"net/url"
	"os"
	"strconv"
	"strings"

	"github.com/jackc/pgx/v5/pgxpool"
)

type Config struct {
	Environment       string
	FixtureAuth       bool
	Origin            string
	Addr              string
	DatabaseURL       string
	ManualDepositCard string
}

func LoadConfig() (Config, error) {
	fixture, err := strconv.ParseBool(setting("FWD_FIXTURE_AUTH", "true"))
	if err != nil {
		return Config{}, errors.New("invalid FWD_FIXTURE_AUTH")
	}
	config := Config{
		Environment:       setting("FWD_ENV", "sandbox"),
		FixtureAuth:       fixture,
		Origin:            setting("FWD_ORIGIN", "http://localhost:8080"),
		Addr:              setting("FWD_ADDR", "127.0.0.1:8081"),
		DatabaseURL:       os.Getenv("DATABASE_URL"),
		ManualDepositCard: setting("FWD_SANDBOX_MANUAL_DEPOSIT_CARD", "0000000000000000"),
	}
	return config, config.validate()
}

func (c Config) validate() error {
	switch c.Environment {
	case "production":
		if c.FixtureAuth {
			return errors.New("fixture authentication is forbidden in production")
		}
		return errors.New("production identity providers are not configured")
	case "sandbox":
	default:
		return errors.New("invalid FWD_ENV")
	}
	origin, err := url.Parse(c.Origin)
	if err != nil || origin.User != nil || origin.Host == "" || c.Origin != origin.Scheme+"://"+origin.Host {
		return errors.New("FWD_ORIGIN must be an exact HTTP origin")
	}
	host := origin.Hostname()
	if (origin.Scheme != "http" && origin.Scheme != "https") || (host != "localhost" && host != "127.0.0.1" && host != "::1") {
		return errors.New("Sandbox requires a loopback HTTP or HTTPS origin")
	}
	if !strings.HasPrefix(c.DatabaseURL, "postgres://") && !strings.HasPrefix(c.DatabaseURL, "postgresql://") {
		return errors.New("DATABASE_URL must be an explicit PostgreSQL URL")
	}
	if _, err := pgxpool.ParseConfig(c.DatabaseURL); err != nil {
		return errors.New("invalid DATABASE_URL")
	}
	return nil
}

func setting(key, fallback string) string {
	if value, ok := os.LookupEnv(key); ok {
		return value
	}
	return fallback
}
