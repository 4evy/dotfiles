import '../module.just'

set default-list
# Run actionlint and the offline zizmor audit
[group('check')]
check:
    actionlint
    zizmor --offline --persona=pedantic .github/workflows .github/actions
