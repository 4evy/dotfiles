[env('SOPS_AGE_KEY_CACHE', 'records')]
_records +args: (_doctor 'records')
    uv run --locked --project tools/records records {{ quote(args) }}
