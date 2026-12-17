package finance

import (
	"context"
	"encoding/json"
	"errors"
	"time"

	"github.com/jackc/pgx/v5"
)

type VoucherPreviewInput struct {
	VoucherID string `json:"voucherId"`
	Recipient string `json:"recipient,omitempty"`
	ClaimID   string `json:"claimId,omitempty"`
	Source    string `json:"source,omitempty"`
}

type voucherTerms struct {
	VoucherID      string    `json:"voucherId"`
	Recipient      Party     `json:"recipient"`
	ClaimID        string    `json:"claimId,omitempty"`
	Source         string    `json:"source"`
	Currency       string    `json:"currency"`
	Value          string    `json:"value"`
	Fee            string    `json:"fee"`
	Savings        string    `json:"savings"`
	WalletDebit    string    `json:"walletDebit"`
	Net            string    `json:"net"`
	Tier           string    `json:"tier"`
	First          bool      `json:"first"`
	PolicyVersion  int       `json:"policyVersion"`
	VoucherVersion int64     `json:"voucherVersion"`
	VoucherExpiry  time.Time `json:"voucherExpiry"`
}

type VoucherPreview struct {
	voucherTerms
	ID              string    `json:"id"`
	Expires         time.Time `json:"expiresAt"`
	WalletAvailable bool      `json:"walletAvailable"`
}

type quoteData struct {
	terms    voucherTerms
	net, fee int64
	walletOK bool
}

func (s VoucherStore) PreviewVoucher(ctx context.Context, actor string, input VoucherPreviewInput) (VoucherPreview, error) {
	if input.Source == "" {
		input.Source = "code"
	}
	if input.Source != "code" && input.Source != "wallet" {
		return VoucherPreview{}, ErrInvalid
	}
	tx, err := s.begin(ctx)
	if err != nil {
		return VoucherPreview{}, err
	}
	defer tx.Rollback(ctx)
	now := s.now()
	v, err := s.load(ctx, tx, input.VoucherID, now)
	if err != nil {
		return VoucherPreview{}, err
	}
	if v.Owner != actor {
		return VoucherPreview{}, ErrMissing
	}
	if err = v.spendable(false); err != nil {
		return VoucherPreview{}, err
	}

	if input.ClaimID != "" {
		if input.Recipient != "" || !uuidPattern.MatchString(input.ClaimID) {
			return VoucherPreview{}, ErrInvalid
		}
		input.Recipient, err = s.claimant(ctx, tx, v.ID, input.ClaimID)
		if err != nil {
			return VoucherPreview{}, err
		}
	}
	recipient, err := s.resolve(ctx, tx, actor, input.Recipient)
	if err != nil {
		return VoucherPreview{}, err
	}
	q, err := s.quote(ctx, tx, v, recipient, input.ClaimID, input.Source, now)
	if err != nil {
		return VoucherPreview{}, err
	}
	if q.net < 5*units {
		return VoucherPreview{}, ErrInvalid
	}
	if input.Source == "wallet" && !q.walletOK {
		return VoucherPreview{}, ErrFunds
	}
	result := VoucherPreview{voucherTerms: q.terms, Expires: minTime(now.Add(5*time.Minute), v.Expires), WalletAvailable: q.walletOK}
	err = tx.QueryRow(ctx, `INSERT INTO voucher_previews (environment,brand_id,voucher_id,payer_id,recipient_id,source,terms,expires_at)
        VALUES ($1,$2,$3,$4,$5,$6,$7,$8) RETURNING id::text`,
		s.Environment, s.Brand, v.ID, actor, recipient.ID, input.Source, q.terms, result.Expires).Scan(&result.ID)
	if err != nil {
		return VoucherPreview{}, err
	}
	return result, tx.Commit(ctx)
}

func minTime(a, b time.Time) time.Time {
	if a.Before(b) {
		return a
	}
	return b
}

func (s VoucherStore) claimant(ctx context.Context, tx pgx.Tx, voucher, id string) (string, error) {
	var actor string
	err := tx.QueryRow(ctx, `SELECT claimant_id::text FROM voucher_claims
        WHERE (environment,brand_id,voucher_id,id)=($1,$2,$3,$4) AND status='pending'`,
		s.Environment, s.Brand, voucher, id).Scan(&actor)
	if errors.Is(err, pgx.ErrNoRows) {
		return "", ErrMissing
	}
	return actor, err
}

func (s VoucherStore) quote(ctx context.Context, tx pgx.Tx, v Voucher, recipient Party, claim, source string, now time.Time) (quoteData, error) {
	tier, verified, err := s.tier(ctx, tx, v.Owner, now)
	if err != nil {
		return quoteData{}, err
	}
	p, err := s.voucherPolicy(ctx, tx, v.Currency, now)
	if err != nil {
		return quoteData{}, err
	}
	var consumed bool
	if err = tx.QueryRow(ctx, `SELECT EXISTS (SELECT 1 FROM voucher_first_use WHERE (environment,brand_id,identity_id)=($1,$2,$3))`,
		s.Environment, s.Brand, v.Owner).Scan(&consumed); err != nil {
		return quoteData{}, err
	}
	fee, ordinary := transferFee(v.value, tier, v.Currency, p, verified && !consumed)
	var available int64
	err = tx.QueryRow(ctx, `SELECT balance-reserved FROM ledger_accounts
        WHERE (environment,brand_id,owner_id,currency)=($1,$2,$3,$4)`, s.Environment, s.Brand, v.Owner, v.Currency).Scan(&available)
	if err != nil {
		return quoteData{}, err
	}
	net, debit := v.value-fee, int64(0)
	if source == "wallet" {
		net, debit = v.value, fee
	}
	return quoteData{terms: voucherTerms{VoucherID: v.ID, Recipient: recipient, ClaimID: claim, Source: source, Currency: v.Currency,
		Value: decimal(v.value), Fee: decimal(fee), Savings: decimal(ordinary - fee), WalletDebit: decimal(debit), Net: decimal(net),
		Tier: tier, First: verified && !consumed, PolicyVersion: p.Version, VoucherVersion: v.Version, VoucherExpiry: v.Expires},
		fee: fee, net: net, walletOK: available >= fee}, nil
}

type storedVoucherQuote struct {
	id      string
	payer   string
	terms   voucherTerms
	expires time.Time
	used    bool
}

func (s VoucherStore) savedQuote(ctx context.Context, tx pgx.Tx, id string) (storedVoucherQuote, error) {
	var q storedVoucherQuote
	if !uuidPattern.MatchString(id) {
		return q, ErrInvalid
	}
	q.id = id
	var body []byte
	err := tx.QueryRow(ctx, `SELECT payer_id::text,terms,expires_at,used FROM voucher_previews WHERE (environment,brand_id,id)=($1,$2,$3)`,
		s.Environment, s.Brand, id).Scan(&q.payer, &body, &q.expires, &q.used)
	if errors.Is(err, pgx.ErrNoRows) {
		return q, ErrMissing
	}
	if err != nil {
		return q, err
	}
	err = json.Unmarshal(body, &q.terms)
	return q, err
}

func (s VoucherStore) revalidate(ctx context.Context, tx pgx.Tx, v Voucher, saved storedVoucherQuote, now time.Time) (quoteData, error) {
	if v.Owner != saved.payer {
		return quoteData{}, ErrStale
	}
	if saved.terms.ClaimID != "" {
		claimant, err := s.claimant(ctx, tx, v.ID, saved.terms.ClaimID)
		if err != nil || claimant != saved.terms.Recipient.ID {
			if err != nil && !errors.Is(err, ErrMissing) {
				return quoteData{}, err
			}
			return quoteData{}, ErrStale
		}
	}
	recipient, err := s.resolve(ctx, tx, v.Owner, saved.terms.Recipient.ID)
	if errors.Is(err, ErrMissing) {
		return quoteData{}, ErrStale
	}
	if err != nil {
		return quoteData{}, err
	}
	q, err := s.quote(ctx, tx, v, recipient, saved.terms.ClaimID, saved.terms.Source, now)
	if err != nil {
		return q, err
	}
	if q.terms != saved.terms || q.net < 5*units {
		return q, ErrStale
	}
	if saved.terms.Source == "wallet" && !q.walletOK {
		return q, ErrFunds
	}
	return q, nil
}

func (s VoucherStore) confirmVoucher(ctx context.Context, tx pgx.Tx, actor, id string, offer bool, now time.Time) (voucherEffect, error) {
	saved, err := s.savedQuote(ctx, tx, id)
	if err != nil {
		return voucherEffect{}, err
	}
	if saved.payer != actor {
		return voucherEffect{}, ErrMissing
	}
	if saved.used {
		return voucherEffect{}, ErrConsumed
	}
	if !now.Before(saved.expires) || (offer && saved.terms.ClaimID != "") {
		return voucherEffect{}, ErrStale
	}
	v, err := s.load(ctx, tx, saved.terms.VoucherID, now)
	if err != nil {
		return voucherEffect{}, err
	}
	if err = v.spendable(false); err != nil {
		return voucherEffect{}, err
	}
	q, err := s.revalidate(ctx, tx, v, saved, now)
	if err != nil {
		return voucherEffect{}, err
	}
	if _, err = tx.Exec(ctx, `UPDATE voucher_previews SET used=true WHERE (environment,brand_id,id)=($1,$2,$3)`,
		s.Environment, s.Brand, id); err != nil {
		return voucherEffect{}, err
	}
	if !offer {
		return s.completeVoucherTransfer(ctx, tx, v, q)
	}
	if _, err = tx.Exec(ctx, `UPDATE voucher_offers SET status='expired' WHERE (environment,brand_id,voucher_id)=($1,$2,$3)
        AND status='open' AND deadline <= $4`, s.Environment, s.Brand, v.ID, now); err != nil {
		return voucherEffect{}, err
	}
	var offerID string
	recipient := q.terms.Recipient.ID
	err = tx.QueryRow(ctx, `INSERT INTO voucher_offers (environment,brand_id,voucher_id,preview_id,recipient_id,deadline)
        VALUES ($1,$2,$3,$4,$5,$6) RETURNING id::text`, s.Environment, s.Brand, v.ID, id, recipient, minTime(now.Add(24*time.Hour), v.Expires)).Scan(&offerID)
	return voucherEffect{voucher: v, other: &recipient, result: VoucherResult{RelatedID: offerID, Status: "offered"}}, err
}

func (s VoucherStore) completeVoucherTransfer(ctx context.Context, tx pgx.Tx, v Voucher, q quoteData) (voucherEffect, error) {
	a, err := s.accounts(ctx, tx, v.Owner, v.Currency)
	if err != nil {
		return voucherEffect{}, err
	}
	source := a.control
	if q.terms.Source == "wallet" {
		if a.available < q.fee {
			return voucherEffect{}, ErrFunds
		}
		source = a.wallet
	}
	if err = s.setState(ctx, tx, v, "transferred"); err != nil {
		return voucherEffect{}, err
	}
	recipient := q.terms.Recipient.ID
	next, err := s.create(ctx, tx, Voucher{Owner: recipient, Beneficiary: recipient, Issuer: v.Issuer, Root: v.Root, Parent: &v.ID, value: q.net,
		Currency: v.Currency, Kind: v.Kind, Expires: v.Expires, Depth: v.Depth, Transfers: v.Transfers + 1})
	if err != nil {
		return voucherEffect{}, err
	}
	if q.terms.First {
		if _, err = tx.Exec(ctx, `INSERT INTO voucher_first_use VALUES ($1,$2,$3,$4)`, s.Environment, s.Brand, v.Owner, v.ID); err != nil {
			return voucherEffect{}, err
		}
	}
	if _, err = tx.Exec(ctx, `UPDATE voucher_claims SET status=CASE WHEN id::text=$4 THEN 'authorized' ELSE 'closed' END
        WHERE (environment,brand_id,voucher_id)=($1,$2,$3) AND status='pending'`, s.Environment, s.Brand, v.ID, q.terms.ClaimID); err != nil {
		return voucherEffect{}, err
	}
	var posted journal
	if q.fee > 0 {
		posted, err = s.post(ctx, tx, "voucher", nil, []posting{{source, v.Currency, "debit", q.fee}, {a.fee, v.Currency, "credit", q.fee}})
	}
	return voucherEffect{voucher: v, journal: posted, other: &recipient, result: VoucherResult{
		RelatedID: next.ID, Status: "transferred", Fee: q.terms.Fee, Savings: q.terms.Savings, Net: q.terms.Net, Source: q.terms.Source}}, err
}

func (s VoucherStore) resolveOffer(ctx context.Context, tx pgx.Tx, actor, id, action string, now time.Time) (voucherEffect, error) {
	if !uuidPattern.MatchString(id) {
		return voucherEffect{}, ErrInvalid
	}
	var voucher, recipient, quoteID, status string
	var deadline time.Time
	err := tx.QueryRow(ctx, `SELECT voucher_id::text,recipient_id::text,preview_id::text,status,deadline
        FROM voucher_offers WHERE (environment,brand_id,id)=($1,$2,$3)`, s.Environment, s.Brand, id).
		Scan(&voucher, &recipient, &quoteID, &status, &deadline)
	if errors.Is(err, pgx.ErrNoRows) {
		return voucherEffect{}, ErrMissing
	}
	if err != nil {
		return voucherEffect{}, err
	}
	v, err := s.load(ctx, tx, voucher, now)
	if err != nil {
		return voucherEffect{}, err
	}
	other := v.Owner
	if action == "cancel_offer" {
		if actor != v.Owner {
			return voucherEffect{}, ErrMissing
		}
		other = recipient
	} else if actor != recipient {
		return voucherEffect{}, ErrMissing
	}
	if status != "open" || !now.Before(deadline) {
		return voucherEffect{}, ErrWindow
	}
	status = "declined"
	if action == "cancel_offer" {
		status = "cancelled"
	}
	effect := voucherEffect{voucher: v, other: &other, result: VoucherResult{RelatedID: id, Status: status}}
	if action == "accept" {
		if err = v.spendable(true); err != nil {
			return voucherEffect{}, err
		}
		saved, err := s.savedQuote(ctx, tx, quoteID)
		if err != nil {
			return voucherEffect{}, err
		}
		q, err := s.revalidate(ctx, tx, v, saved, now)
		if err != nil {
			return voucherEffect{}, err
		}
		effect, err = s.completeVoucherTransfer(ctx, tx, v, q)
		if err != nil {
			return voucherEffect{}, err
		}
		effect.other = &other
		status = "accepted"
	}
	_, err = tx.Exec(ctx, `UPDATE voucher_offers SET status=$4 WHERE (environment,brand_id,id)=($1,$2,$3)`, s.Environment, s.Brand, id, status)
	return effect, err
}

func (s VoucherStore) declineClaim(ctx context.Context, tx pgx.Tx, actor, id string, now time.Time) (voucherEffect, error) {
	if !uuidPattern.MatchString(id) {
		return voucherEffect{}, ErrInvalid
	}
	var voucher, claimant string
	err := tx.QueryRow(ctx, `SELECT voucher_id::text,claimant_id::text FROM voucher_claims
        WHERE (environment,brand_id,id)=($1,$2,$3) AND status='pending'`, s.Environment, s.Brand, id).Scan(&voucher, &claimant)
	if errors.Is(err, pgx.ErrNoRows) {
		return voucherEffect{}, ErrMissing
	}
	if err != nil {
		return voucherEffect{}, err
	}
	v, err := s.load(ctx, tx, voucher, now)
	if err != nil {
		return voucherEffect{}, err
	}
	if v.Owner != actor {
		return voucherEffect{}, ErrMissing
	}
	_, err = tx.Exec(ctx, `UPDATE voucher_claims SET status='declined' WHERE (environment,brand_id,id)=($1,$2,$3)`, s.Environment, s.Brand, id)
	return voucherEffect{voucher: v, other: &claimant, result: VoucherResult{RelatedID: id, Status: "declined"}}, err
}
