package server

import (
	"errors"
	"github.com/arashdm2020/FWD/backend/internal/dbrole"
	"net/url"
	"os"
	"strconv"
	"strings"

	"github.com/jackc/pgx/v5/pgxpool"
)

type Config struct {
	TelegramBotToken           string
	TelegramWebhookSecret      string
	ProductionIdentityOnly     bool
	ProductionFinancialRelease bool
	Environment                string
	FixtureAuth                bool
	PrivateReadOnly            bool
	Origin                     string
	Addr                       string
	DatabaseURL                string
	ManualDepositCard          string
}

func LoadConfig() (Config, error) { return loadConfig(false, false) }

// LoadPreflightConfig reads the restricted consumer credential without
// exposing it through the process environment.
func LoadPreflightConfig() (Config, error) { return loadConfig(true, false) }

// LoadReleaseConfig is used only by the separately authorized release entrypoint.
func LoadReleaseConfig() (Config, error) { return loadConfig(true, true) }

func (c Config) ProductionRoutesEnabled() bool {
	return c.ProductionIdentityOnly || c.ProductionFinancialRelease
}

func loadConfig(preflight, release bool) (Config, error) {
	fixture, err := strconv.ParseBool(setting("FWD_FIXTURE_AUTH", "true"))
	if err != nil {
		return Config{}, errors.New("invalid FWD_FIXTURE_AUTH")
	}
	privateReadOnly, err := strconv.ParseBool(setting("FWD_PRIVATE_READ_ONLY", "false"))
	if err != nil {
		return Config{}, errors.New("invalid FWD_PRIVATE_READ_ONLY")
	}
	config := Config{
		PrivateReadOnly:   privateReadOnly,
		Environment:       setting("FWD_ENV", "sandbox"),
		FixtureAuth:       fixture,
		Origin:            setting("FWD_ORIGIN", "http://localhost:8080"),
		Addr:              setting("FWD_ADDR", "127.0.0.1:8081"),
		DatabaseURL:       os.Getenv("DATABASE_URL"),
		ManualDepositCard: setting("FWD_SANDBOX_MANUAL_DEPOSIT_CARD", "0000000000000000"),
	}

	if preflight {
		if config.Environment != "production" {
			return Config{}, errors.New("preflight requires production")
		}
		value, err := dbrole.ReadSecret(os.Getenv("FWD_CONSUMER_DATABASE_URL_FILE"))
		if err != nil {
			return Config{}, errors.New("consumer database credential unavailable")
		}
		config.DatabaseURL = value
	}
	if config.Environment == "production" {
		mode := os.Getenv("FWD_PRODUCTION_MODE")
		config.ProductionIdentityOnly = mode == "identity-only" && !release
		config.ProductionFinancialRelease = mode == "financial-release" && release

		token, err := dbrole.ReadSecret(os.Getenv("FWD_TELEGRAM_BOT_TOKEN_FILE"))
		if err != nil {
			return Config{}, errors.New("Telegram bot token file unavailable")
		}
		config.TelegramBotToken = token
		if file := os.Getenv("FWD_TELEGRAM_WEBHOOK_SECRET_FILE"); file != "" {
			secret, err := dbrole.ReadSecret(file)
			if err != nil || !telegramWebhookSecretPattern.MatchString(secret) {
				return Config{}, errors.New("invalid Telegram webhook secret file")
			}
			config.TelegramWebhookSecret = secret
		}

	}

	return config, config.validate()

}

func (c Config) validate() error {
	if c.PrivateReadOnly && c.Environment != "sandbox" {
		return errors.New("private read-only mode requires sandbox")
	}
	switch c.Environment {
	case "production":
		if c.FixtureAuth {
			return errors.New("fixture authentication is forbidden in production")
		}

		if !c.ProductionRoutesEnabled() {
			return errors.New(
				"production financial mode is not enabled",
			)
		}

		if c.TelegramBotToken == "" {
			return errors.New(
				"Telegram identity provider is not configured",
			)
		}

	case "sandbox":
	default:
		return errors.New("invalid FWD_ENV")
	}
	origin, err := url.Parse(c.Origin)
	if err != nil || origin.User != nil || origin.Host == "" || c.Origin != origin.Scheme+"://"+origin.Host {
		return errors.New("FWD_ORIGIN must be an exact HTTP origin")
	}
	host := origin.Hostname()
	if c.Environment == "production" {
		if origin.Scheme != "https" ||
			host == "localhost" ||
			host == "127.0.0.1" ||
			host == "::1" {
			return errors.New(
				"production requires an HTTPS origin",
			)
		}
	}

	if c.Environment == "sandbox" &&
		((origin.Scheme != "http" &&
			origin.Scheme != "https") ||
			(host != "localhost" &&
				host != "127.0.0.1" &&
				host != "::1")) {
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
