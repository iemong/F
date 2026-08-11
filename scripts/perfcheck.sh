#!/bin/bash
# 対話の応答性を計測する。
#
#   scripts/perfcheck.sh guard              計算量ガード（CIと同じもの。数秒）
#   scripts/perfcheck.sh summarize <log>    --autotest のログを集計
#
# アプリのビルド・起動は XcodeBuildMCP 経由と決まっている（CLAUDE.md）ので、
# このスクリプトはビルドしない。--autotest の実行はツール側で行い、
# 出力を summarize に渡す。
set -euo pipefail
cd "$(dirname "$0")/.."

usage() {
    sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'
    exit 1
}

guard() {
    echo "== 計算量ガード（AppCore） =="
    echo "再描画のたびに呼ばれる経路が線形のままかを見る。"
    echo "壊れている場合は 4 分ほどかかる（遅いこと自体が失敗条件のため）。"
    echo
    swift test --package-path Packages/AppCore 2>&1 \
        | grep -E '性能ガード|線形|実機カード規模|Test run with' \
        | sed 's/^/  /'
}

summarize() {
    local log="${1:-}"
    [ -f "$log" ] || { echo "ログが見つからない: $log" >&2; exit 1; }
    echo "== --autotest の集計: $log =="
    echo
    awk -F'\t' '
        function pct(a, n, p,   i) { i = int(n * p / 100); if (i < 1) i = 1; return a[i] }
        {
            pass = $1
            g = $3; a = $4; d = $5
            gsub(/[^0-9.]/, "", g); gsub(/[^0-9.]/, "", a); gsub(/[^0-9.]/, "", d)
            if (a == "") next
            n[pass]++
            app[pass, n[pass]] = a + 0
            dec[pass, n[pass]] = d + 0
            glass[pass, n[pass]] = g + 0
            if (a + 0 > worst[pass]) { worst[pass] = a + 0; worstfile[pass] = $2 }
            sumapp[pass] += a + 0
            if (g + 0 > 0) { glasscount[pass]++; sumglass[pass] += g + 0 }
        }
        END {
            for (p in n) {
                cnt = n[p]
                for (i = 1; i <= cnt; i++) sa[i] = app[p, i]
                # 挿入ソート（件数が高々数千なので十分）
                for (i = 2; i <= cnt; i++) {
                    v = sa[i]; j = i - 1
                    while (j > 0 && sa[j] > v) { sa[j+1] = sa[j]; j-- }
                    sa[j+1] = v
                }
                printf "%s  n=%d\n", p, cnt
                printf "  アプリ処理  p50 %.1fms   p95 %.1fms   最大 %.1fms (%s)\n",
                    pct(sa, cnt, 50), pct(sa, cnt, 95), worst[p], worstfile[p]
                printf "  平均        %.1fms\n", sumapp[p] / cnt
                if (glasscount[p] > 0)
                    printf "  実提示      平均 %.1fms（%d件で計測。0msはウィンドウ非表示で計測不能）\n",
                        sumglass[p] / glasscount[p], glasscount[p]
                printf "\n"
            }
        }
    ' "$log"
    cat <<'NOTE'
読み方:
  PASS1 = 往路（先読みが効いていない初回）
  PASS2 = 復路（キャッシュヒット。ここが体感のキー送り速度）
  アプリ処理 = キー押下から描画コマンド提出まで。docs/performance.md の目標は
               ヒット時 0.1ms、キャッシュミス時 M262 300ms 以内。
  実提示     = present 完了まで。ウィンドウが隠れていると 0ms になり計測できない。
NOTE
}

case "${1:-}" in
    guard) guard ;;
    summarize) shift; summarize "${1:-}" ;;
    *) usage ;;
esac
