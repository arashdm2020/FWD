package finance

import (
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"strconv"
	"time"

	"github.com/jackc/pgx/v5"
)

func (s MerchantStore) merchantEvent(ctx context.Context, tx pgx.Tx, service, aggregate, kind string, result MerchantResult, j journal, now time.Time) error {
	var id string
	var version int
	err := tx.QueryRow(ctx, `SELECT coalesce(max(state_version),0)+1 FROM merchant_events
        WHERE (environment,brand_id,service_id,aggregate_id)=($1,$2,$3,$4)`, s.Environment, s.Brand, service, aggregate).Scan(&version)
	if err != nil {
		return err
	}
	result.Version = version
	causation := result.OperationID
	if causation == "" {
		causation = result.Reference
	}
	err = tx.QueryRow(ctx, `INSERT INTO merchant_events (environment,brand_id,service_id,aggregate_id,state_version,event_type,reference,payload,occurred_at,causation_id)
        VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10) RETURNING id::text`,
		s.Environment, s.Brand, service, aggregate, version, kind, result.Reference, result, now, causation).Scan(&id)
	if err != nil {
		return err
	}
	if _, err = tx.Exec(ctx, `INSERT INTO merchant_deliveries (environment,brand_id,service_id,destination_id,event_id,due_at)
        SELECT environment,brand_id,service_id,id,$4,$5 FROM merchant_destinations
        WHERE (environment,brand_id,service_id)=($1,$2,$3) AND enabled`, s.Environment, s.Brand, service, id, now); err != nil {
		return err
	}
	if j.id != "" {
		_, err = tx.Exec(ctx, `INSERT INTO financial_outbox (environment,brand_id,journal_id,event_type,payload)
            VALUES ($1,$2,$3,$4,$5)`, s.Environment, s.Brand, j.id, kind, result)
	}
	return err
}

type webhookEnvelope struct {
	ID         string          `json:"id"`
	Service    string          `json:"serviceId"`
	Aggregate  string          `json:"aggregateId"`
	Version    int             `json:"stateVersion"`
	Schema     int             `json:"schemaVersion"`
	KeyVersion int             `json:"keyVersion"`
	Type       string          `json:"type"`
	Occurred   time.Time       `json:"occurredAt"`
	Reference  string          `json:"reference"`
	Payload    json.RawMessage `json:"payload"`
}

type deliveryLease struct {
	webhookEnvelope
	destination, token string
	attempt, retries   int
}

func (s MerchantStore) claimDelivery(ctx context.Context) (deliveryLease, error) {
	var l deliveryLease
	tx, err := s.DB.Begin(ctx)
	if err != nil {
		return l, err
	}
	defer tx.Rollback(ctx)
	now := s.now()
	err = tx.QueryRow(ctx, `SELECT d.service_id::text,d.destination_id::text,d.event_id::text,d.attempts,d.retry_count,
        e.aggregate_id,e.state_version,e.event_type,e.occurred_at,e.reference,e.payload,md.key_version
        FROM merchant_deliveries d JOIN merchant_events e ON (d.environment,d.brand_id,d.service_id,d.event_id)=(e.environment,e.brand_id,e.service_id,e.id)
        JOIN merchant_destinations md ON (d.environment,d.brand_id,d.service_id,d.destination_id)=(md.environment,md.brand_id,md.service_id,md.id)
        WHERE (d.environment,d.brand_id)=($1,$2) AND md.enabled AND
            (d.status='pending' AND d.due_at<=$3 OR d.status='leased' AND d.lease_until<=$3)
        ORDER BY d.due_at,e.occurred_at,d.event_id LIMIT 1 FOR UPDATE OF d SKIP LOCKED`, s.Environment, s.Brand, now).
		Scan(&l.Service, &l.destination, &l.ID, &l.attempt, &l.retries, &l.Aggregate, &l.Version, &l.Type, &l.Occurred, &l.Reference, &l.Payload, &l.KeyVersion)
	if err != nil {
		return l, err
	}
	l.Schema = 1
	if l.attempt > 0 {
		if _, err = tx.Exec(ctx, `UPDATE merchant_delivery_attempts SET finished_at=$7,outcome='lease_expired'
            WHERE (environment,brand_id,service_id,destination_id,event_id,attempt)=($1,$2,$3,$4,$5,$6) AND finished_at IS NULL`,
			s.Environment, s.Brand, l.Service, l.destination, l.ID, l.attempt, now); err != nil {
			return l, err
		}
	}
	if l.retries >= 7 {
		_, err = tx.Exec(ctx, `UPDATE merchant_deliveries SET status='dead',lease=NULL,lease_until=NULL,safe_error='retry_limit'
            WHERE (environment,brand_id,service_id,destination_id,event_id)=($1,$2,$3,$4,$5)`, s.Environment, s.Brand, l.Service, l.destination, l.ID)
		if err != nil {
			return l, err
		}
		if err = tx.Commit(ctx); err != nil {
			return l, err
		}
		return l, pgx.ErrNoRows
	}
	l.attempt++
	l.retries++
	err = tx.QueryRow(ctx, `UPDATE merchant_deliveries SET status='leased',attempts=$6,retry_count=$7,lease=gen_random_uuid(),lease_until=$8
        WHERE (environment,brand_id,service_id,destination_id,event_id)=($1,$2,$3,$4,$5) RETURNING lease::text`,
		s.Environment, s.Brand, l.Service, l.destination, l.ID, l.attempt, l.retries, now.Add(30*time.Second)).Scan(&l.token)
	if err != nil {
		return l, err
	}
	if _, err = tx.Exec(ctx, `INSERT INTO merchant_delivery_attempts VALUES ($1,$2,$3,$4,$5,$6,$7,NULL,NULL)`,
		s.Environment, s.Brand, l.Service, l.destination, l.ID, l.attempt, now); err != nil {
		return l, err
	}
	return l, tx.Commit(ctx)
}

func (s MerchantStore) webhookSignature(service, destination string, version int, issued int64, id string, raw []byte) string {
	secret := s.Keys.hmac("sandbox-webhook-key:v1", s.Environment+"/"+s.Brand+"/"+service+"/"+destination, strconv.Itoa(version))
	mac := hmac.New(sha256.New, secret)
	mac.Write([]byte(strconv.FormatInt(issued, 10) + "." + id + "."))
	mac.Write(raw)
	return hex.EncodeToString(mac.Sum(nil))
}

func (s MerchantStore) receiveSandbox(ctx context.Context, service, destination, eventID string, keyVersion int, issued int64, raw []byte, signature string) error {
	now := s.now()
	if s.Environment != "sandbox" || issued < now.Unix()-300 || issued > now.Unix()+300 || len(raw) > 32768 ||
		!uuidPattern.MatchString(service) || !uuidPattern.MatchString(destination) || !uuidPattern.MatchString(eventID) {
		return ErrMerchantAuth
	}
	expected := s.webhookSignature(service, destination, keyVersion, issued, eventID, raw)
	if !hmac.Equal([]byte(signature), []byte(expected)) {
		return ErrMerchantAuth
	}
	var event webhookEnvelope
	if err := json.Unmarshal(raw, &event); err != nil || event.Service != service || event.ID != eventID || event.KeyVersion != keyVersion || event.Version < 1 || event.Schema != 1 {
		return ErrMerchantAuth
	}
	tx, err := s.DB.Begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)
	var activeVersion int
	err = tx.QueryRow(ctx, `SELECT key_version FROM merchant_destinations
        WHERE (environment,brand_id,service_id,id)=($1,$2,$3,$4) AND enabled AND consumer='sandbox_local' FOR UPDATE`,
		s.Environment, s.Brand, service, destination).Scan(&activeVersion)
	if errors.Is(err, pgx.ErrNoRows) || err == nil && activeVersion != keyVersion {
		return ErrMerchantAuth
	}
	if err != nil {
		return err
	}
	tag, err := tx.Exec(ctx, `INSERT INTO merchant_consumer_events VALUES ($1,$2,$3,$4,$5,$6) ON CONFLICT DO NOTHING`,
		s.Environment, s.Brand, service, destination, eventID, now)
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		return tx.Commit(ctx)
	}
	var version int
	err = tx.QueryRow(ctx, `SELECT version FROM merchant_consumer_state
        WHERE (environment,brand_id,service_id,consumer_id,aggregate_id)=($1,$2,$3,$4,$5)`,
		s.Environment, s.Brand, service, destination, event.Aggregate).Scan(&version)
	if err != nil && !errors.Is(err, pgx.ErrNoRows) {
		return err
	}
	if event.Version <= version {
		return tx.Commit(ctx)
	}
	if event.Version > version+1 {
		// The controlled local receiver resolves a version gap from the authoritative event stream.
		if err = tx.QueryRow(ctx, `SELECT state_version,payload FROM merchant_events
            WHERE (environment,brand_id,service_id,aggregate_id)=($1,$2,$3,$4) ORDER BY state_version DESC LIMIT 1`,
			s.Environment, s.Brand, service, event.Aggregate).Scan(&event.Version, &event.Payload); err != nil {
			return err
		}
	}
	_, err = tx.Exec(ctx, `INSERT INTO merchant_consumer_state VALUES ($1,$2,$3,$4,$5,$6,$7)
        ON CONFLICT (environment,brand_id,service_id,consumer_id,aggregate_id) DO UPDATE SET
        version=excluded.version,state=excluded.state WHERE merchant_consumer_state.version<excluded.version`,
		s.Environment, s.Brand, service, destination, event.Aggregate, event.Version, event.Payload)
	if err != nil {
		return err
	}
	return tx.Commit(ctx)
}

var merchantRetry = []time.Duration{time.Minute, 5 * time.Minute, 30 * time.Minute, 2 * time.Hour, 6 * time.Hour, 24 * time.Hour}

func (s MerchantStore) finishDelivery(ctx context.Context, l deliveryLease, delivered bool) error {
	tx, err := s.DB.Begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)
	now := s.now()
	status, outcome, due := "delivered", "acknowledged", now
	var safe *string
	var ack *time.Time = &now
	if !delivered {
		value := "sandbox_receiver_failed"
		safe, ack, outcome = &value, nil, "failed"
		status = "dead"
		if l.retries <= len(merchantRetry) {
			status, due = "pending", now.Add(merchantRetry[l.retries-1])
		}
	}
	tag, err := tx.Exec(ctx, `UPDATE merchant_deliveries SET status=$7,due_at=$8,lease=NULL,lease_until=NULL,safe_error=$9,acknowledged_at=$10
        WHERE (environment,brand_id,service_id,destination_id,event_id,lease)=($1,$2,$3,$4,$5,$6) AND status='leased'`,
		s.Environment, s.Brand, l.Service, l.destination, l.ID, l.token, status, due, safe, ack)
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		return nil
	}
	if _, err = tx.Exec(ctx, `UPDATE merchant_delivery_attempts SET finished_at=$7,outcome=$8
        WHERE (environment,brand_id,service_id,destination_id,event_id,attempt)=($1,$2,$3,$4,$5,$6)`,
		s.Environment, s.Brand, l.Service, l.destination, l.ID, l.attempt, now, outcome); err != nil {
		return err
	}
	return tx.Commit(ctx)
}

func (s MerchantStore) RunMerchantDelivery(ctx context.Context) error {
	if s.Environment != "sandbox" || s.Keys == nil {
		return ErrPolicy
	}
	for range 20 {
		l, err := s.claimDelivery(ctx)
		if errors.Is(err, pgx.ErrNoRows) {
			return nil
		}
		if err != nil {
			return err
		}
		raw, err := json.Marshal(l.webhookEnvelope)
		if err != nil {
			return err
		}
		issued := s.now().Unix()
		signature := s.webhookSignature(l.Service, l.destination, l.KeyVersion, issued, l.ID, raw)
		err = s.receiveSandbox(ctx, l.Service, l.destination, l.ID, l.KeyVersion, issued, raw, signature)
		if err = s.finishDelivery(ctx, l, err == nil); err != nil {
			return err
		}
	}
	return nil
}

func (s MerchantStore) ReplayDelivery(ctx context.Context, p MerchantPrincipal, eventID, destination string) error {
	if !uuidPattern.MatchString(eventID) || !uuidPattern.MatchString(destination) {
		return ErrInvalid
	}
	tx, err := s.begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)
	if err = s.authorize(ctx, tx, p, "manage"); err != nil {
		return err
	}
	tag, err := tx.Exec(ctx, `UPDATE merchant_deliveries SET status='pending',due_at=$6,retry_count=0,safe_error=NULL,acknowledged_at=NULL
        WHERE (environment,brand_id,service_id,destination_id,event_id)=($1,$2,$3,$4,$5) AND status IN ('dead','delivered')`,
		s.Environment, s.Brand, p.Service, destination, eventID, s.now())
	if err != nil {
		return err
	}
	if tag.RowsAffected() != 1 {
		return ErrMissing
	}
	if err = s.audit(ctx, tx, p, "delivery.replay", eventID); err != nil {
		return err
	}
	return tx.Commit(ctx)
}
