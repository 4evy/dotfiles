import '../module.just'

set default-list
# Check the Bun workspace
[group('check')]
check: (_doctor 'bun')
    bun run check
# Install checkout packages through the root workspace lock
[group('dev')]
install:
    bun install --frozen-lockfile
