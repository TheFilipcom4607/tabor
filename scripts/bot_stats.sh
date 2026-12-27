#!/bin/bash
# AI bot visits to zlaptabor.app and thefilip.com, from site's proxy.ts via the Worker (proxy/src/stats.js).
#   scripts/bot_stats.sh        the last 7 days
#   scripts/bot_stats.sh 30     the last 30 (Analytics Engine keeps about three months)
#
# Needs a Cloudflare API token with Account Analytics Read in ~/.cloudflare-logs-token.
set -euo pipefail

DAYS=${1:-7}
ACCOUNT=519d65ee3bbe284f533cac8b3acb08aa
TOKEN=$(cat ~/.cloudflare-logs-token)

sql() {
  curl -sf "https://api.cloudflare.com/client/v4/accounts/$ACCOUNT/analytics_engine/sql" \
    -H "Authorization: Bearer $TOKEN" --data-binary "$1"
}

SINCE="timestamp > NOW() - INTERVAL '$DAYS' DAY"

echo "bots (last ${DAYS}d / 24h)"
sql "SELECT blob1 AS bot,
       sum(_sample_interval) AS total,
       sumIf(_sample_interval, timestamp > NOW() - INTERVAL '1' DAY) AS last24h
     FROM site_bots WHERE $SINCE GROUP BY bot ORDER BY total DESC FORMAT TabSeparated" |
  awk -F'\t' '{ printf "  %-22s %7s  (%s in 24h)\n", $1, $2, $3 }'

echo
echo "live user-triggered AI fetches (last ${DAYS}d)"
sql "SELECT blob1 AS bot, blob2 AS host, blob3 AS path, sum(_sample_interval) AS hits
     FROM site_bots
     WHERE $SINCE AND blob1 IN ('ChatGPT-User', 'Claude-User', 'Perplexity-User', 'MistralAI-User', 'DuckAssistBot')
     GROUP BY bot, host, path ORDER BY hits DESC LIMIT 25 FORMAT TabSeparated" |
  awk -F'\t' '{ printf "  %5s  %-16s %s%s\n", $4, $1, $2, $3 }'

echo
echo "top pages across all AI bots (last ${DAYS}d)"
sql "SELECT blob1 AS bot, blob2 AS host, blob3 AS path, sum(_sample_interval) AS hits
     FROM site_bots WHERE $SINCE
     GROUP BY bot, host, path ORDER BY hits DESC LIMIT 25 FORMAT TabSeparated" |
  awk -F'\t' '{ printf "  %5s  %-20s %s%s\n", $4, $1, $2, $3 }'

echo
echo "daily totals (Warsaw date, last ${DAYS}d)"
sql "SELECT blob4 AS day,
       sum(_sample_interval) AS total,
       sumIf(_sample_interval, blob1 IN ('ChatGPT-User', 'Claude-User', 'Perplexity-User', 'MistralAI-User', 'DuckAssistBot')) AS live_ai,
       sumIf(_sample_interval, blob1 IN ('HatchFeed', 'meta-webindexer', 'Meta-ExternalAgent', 'Meta-ExternalFetcher')) AS meta
     FROM site_bots WHERE $SINCE GROUP BY day ORDER BY day FORMAT TabSeparated" |
  awk -F'\t' '{ printf "  %-10s %7s total  %5s live-AI  %6s meta\n", $1, $2, $3, $4 }'
