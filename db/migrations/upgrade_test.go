package migrations

import (
	"context"
	"os"
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
)

func TestUpgradeFromPhaseOne(t *testing.T) {
	url := os.Getenv("FWD_TEST_DATABASE_URL")
	if url == "" {
		t.Skip("FWD_TEST_DATABASE_URL is required")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	admin, err := pgxpool.New(ctx, url)
	if err != nil {
		t.Fatal(err)
	}
	defer admin.Close()
	if _, err = admin.Exec(ctx, "CREATE SCHEMA upgrade_test"); err != nil {
		t.Fatal(err)
	}
	defer admin.Exec(context.Background(), "DROP SCHEMA upgrade_test CASCADE")
	cfg, err := pgxpool.ParseConfig(url)
	if err != nil {
		t.Fatal(err)
	}
	cfg.ConnConfig.RuntimeParams["search_path"] = "upgrade_test"
	db, err := pgxpool.NewWithConfig(ctx, cfg)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if err = apply(ctx, db, versions[:2]); err != nil {
		t.Fatal(err)
	}
	if Ready(ctx, db) {
		t.Fatal("Phase 1 database reported Phase 2 readiness")
	}
	if _, err = db.Exec(ctx, `UPDATE locale_preferences SET locale='fa'`); err != nil {
		t.Fatal(err)
	}
	if err = Apply(ctx, db); err != nil {
		t.Fatal(err)
	}
	var locale string
	if err = db.QueryRow(ctx, `SELECT locale FROM locale_preferences`).Scan(&locale); err != nil || locale != "fa" || !Ready(ctx, db) {
		t.Fatalf("upgrade lost existing preference or readiness: %q %v", locale, err)
	}
}

func TestUpgradeFromPhaseTwo(t *testing.T) {
	url := os.Getenv("FWD_TEST_DATABASE_URL")
	if url == "" {
		t.Skip("FWD_TEST_DATABASE_URL is required")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	admin, err := pgxpool.New(ctx, url)
	if err != nil {
		t.Fatal(err)
	}
	defer admin.Close()
	if _, err = admin.Exec(ctx, "CREATE SCHEMA phase_three_upgrade"); err != nil {
		t.Fatal(err)
	}
	defer admin.Exec(context.Background(), "DROP SCHEMA phase_three_upgrade CASCADE")
	cfg, err := pgxpool.ParseConfig(url)
	if err != nil {
		t.Fatal(err)
	}
	cfg.ConnConfig.RuntimeParams["search_path"] = "phase_three_upgrade"
	db, err := pgxpool.NewWithConfig(ctx, cfg)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if err = apply(ctx, db, versions[:4]); err != nil {
		t.Fatal(err)
	}
	if Ready(ctx, db) {
		t.Fatal("Phase 2 database reported Phase 3 readiness")
	}
	if err = Apply(ctx, db); err != nil {
		t.Fatal(err)
	}
	var openings, accounts int
	var tier string
	if err = db.QueryRow(ctx, `SELECT (SELECT count(*) FROM journals WHERE kind='opening'),
        (SELECT count(*) FROM ledger_accounts WHERE purpose='voucher' AND balance=0),
        fwd_tier('sandbox','fwd','046a7ac5-3777-4d2d-8e58-1fc1cb0e03f5',now())`).Scan(&openings, &accounts, &tier); err != nil {
		t.Fatal(err)
	}
	if openings != 4 || accounts != 2 || tier != "vip" || !Ready(ctx, db) {
		t.Fatalf("unexpected upgraded data: %d %d %s", openings, accounts, tier)
	}
}

func TestUpgradeFromPhaseThree(t *testing.T) {
	url := os.Getenv("FWD_TEST_DATABASE_URL")
	if url == "" {
		t.Skip("FWD_TEST_DATABASE_URL is required")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	admin, err := pgxpool.New(ctx, url)
	if err != nil {
		t.Fatal(err)
	}
	defer admin.Close()
	if _, err = admin.Exec(ctx, "CREATE SCHEMA phase_four_upgrade"); err != nil {
		t.Fatal(err)
	}
	defer admin.Exec(context.Background(), "DROP SCHEMA phase_four_upgrade CASCADE")
	cfg, err := pgxpool.ParseConfig(url)
	if err != nil {
		t.Fatal(err)
	}
	cfg.ConnConfig.RuntimeParams["search_path"] = "phase_four_upgrade"
	db, err := pgxpool.NewWithConfig(ctx, cfg)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if err = apply(ctx, db, versions[:6]); err != nil {
		t.Fatal(err)
	}
	if Ready(ctx, db) {
		t.Fatal("Phase 3 database reported Phase 4 readiness")
	}
	if err = Apply(ctx, db); err != nil {
		t.Fatal(err)
	}
	var openings, accounts int
	if err = db.QueryRow(ctx, `SELECT (SELECT count(*) FROM journals WHERE kind='opening'),
        (SELECT count(*) FROM ledger_accounts WHERE purpose='merchant' AND balance=0)`).Scan(&openings, &accounts); err != nil {
		t.Fatal(err)
	}
	if openings != 4 || accounts != 4 || !Ready(ctx, db) {
		t.Fatalf("unexpected upgraded data: %d %d", openings, accounts)
	}
}

func TestUpgradePayoutDispatchIntent(t *testing.T) {
	url := os.Getenv("FWD_TEST_DATABASE_URL")
	if url == "" {
		t.Skip("FWD_TEST_DATABASE_URL is required")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	admin, err := pgxpool.New(ctx, url)
	if err != nil {
		t.Fatal(err)
	}
	defer admin.Close()
	if _, err = admin.Exec(ctx, "CREATE SCHEMA payout_controls_upgrade"); err != nil {
		t.Fatal(err)
	}
	defer admin.Exec(context.Background(), "DROP SCHEMA payout_controls_upgrade CASCADE")
	cfg, err := pgxpool.ParseConfig(url)
	if err != nil {
		t.Fatal(err)
	}
	cfg.ConnConfig.RuntimeParams["search_path"] = "payout_controls_upgrade"
	db, err := pgxpool.NewWithConfig(ctx, cfg)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if err = apply(ctx, db, versions[:8]); err != nil {
		t.Fatal(err)
	}
	if Ready(ctx, db) {
		t.Fatal("Phase 4 database reported current readiness")
	}
	if err = apply(ctx, db, versions[:11]); err != nil {
		t.Fatal(err)
	}
	var id string
	err = db.QueryRow(ctx, `INSERT INTO sandbox_payouts
	    (environment,brand_id,buyer_id,request_key,destination,gross,fee,status,expires_at,executor,policy_version)
	    SELECT environment,brand_id,user_id,'upgrade-check','SIM-TRON-FIXTURE',1000000,17500,
	        'unknown',clock_timestamp(),user_id,1 FROM wallets
	    WHERE environment='sandbox' AND brand_id='fwd' ORDER BY user_id LIMIT 1 RETURNING id::text`).Scan(&id)
	if err != nil {
		t.Fatal(err)
	}
	if err = apply(ctx, db, versions[:14]); err != nil {
		t.Fatal(err)
	}
	if err = apply(ctx, db, versions[:17]); err != nil {
		t.Fatal(err)
	}
	if _, err = db.Exec(ctx, `
 INSERT INTO sandbox_chain_events VALUES ('sandbox','fwd','TRON',repeat('a',64),0,'SIM-USDT-TRON','SIM-UPGRADE',1,true,true,
   (SELECT buyer_id FROM sandbox_payouts WHERE id=$1),clock_timestamp());
 `, id); err != nil {
		t.Fatal(err)
	}
	if _, err = db.Exec(ctx, `INSERT INTO sandbox_chain_orphans SELECT environment,brand_id,network,txid,event_index,observer_id,observed_at,NULL,0 FROM sandbox_chain_events`); err != nil {
		t.Fatal(err)
	}
	if _, err = db.Exec(ctx, `INSERT INTO sandbox_chain_reinclusions SELECT environment,brand_id,network,txid,event_index,observer_id,'SIM-OLD-EVIDENCE',recorded_at FROM sandbox_chain_orphans`); err != nil {
		t.Fatal(err)
	}
	if err = Apply(ctx, db); err != nil {
		t.Fatal(err)
	}
	var cycle int
	if err = db.QueryRow(ctx, `SELECT cycle FROM sandbox_chain_reinclusions WHERE block_reference='SIM-OLD-EVIDENCE'`).Scan(&cycle); err != nil || cycle != 1 {
		t.Fatalf("migration did not preserve existing evidence as cycle one: %d %v", cycle, err)
	}
	var intent, status string
	var routeVersion int
	err = db.QueryRow(ctx, `SELECT dispatch_intent::text,status,route_version FROM sandbox_payouts WHERE id=$1`, id).
		Scan(&intent, &status, &routeVersion)
	if err != nil {
		t.Fatal(err)
	}
	if intent != id || status != "unknown" || routeVersion != 1 || !Ready(ctx, db) {
		t.Fatalf("unexpected migrated payout: %s %s %d", intent, status, routeVersion)
	}
}
