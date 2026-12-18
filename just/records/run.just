[env('SOPS_AGE_KEY_CACHE', 'records')]
_records +args: (_doctor 'records')
    tools/records/main.py {{ quote(args) }}
