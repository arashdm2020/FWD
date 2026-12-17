INSERT INTO brands VALUES ('sandbox', 'fwd');

INSERT INTO users (environment, brand_id, id, username, display_name)
VALUES ('sandbox', 'fwd', '046a7ac5-3777-4d2d-8e58-1fc1cb0e03f4', 'SandboxDemo', 'Sandbox Demo');

INSERT INTO locale_preferences VALUES
    ('sandbox', 'fwd', '046a7ac5-3777-4d2d-8e58-1fc1cb0e03f4', 'en');

INSERT INTO identity_links VALUES
    ('sandbox', 'fwd', 'sandbox-web', 'demo', '046a7ac5-3777-4d2d-8e58-1fc1cb0e03f4'),
    ('sandbox', 'fwd', 'sandbox-telegram', 'demo', '046a7ac5-3777-4d2d-8e58-1fc1cb0e03f4');
