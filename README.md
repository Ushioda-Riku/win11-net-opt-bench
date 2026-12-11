# win11-net-opt-bench

Windows 11 のネットワーク設定を変更する前後で、遅延・DNS・HTTP TTFB・スループット・バッファブロートを定点計測し、必要なら元に戻せるようにした PowerShell スクリプト集です。
自分の環境調整用に書いたものですが、同じように計測しながら設定を試したい人の参考になれば幸いです。

## コンセプト

- `backup_baseline.ps1`: 変更前のアダプタ・MTU・DNS・TCP グローバル・NIC 詳細設定を JSON に保存
- `net_bench.ps1`: 並列 ICMP ping / ジッタ、Cold・Warm DNS 解決時間、HTTP TTFB (IPv4/IPv6)、Cloudflare 下り 25MB / 上り 5MB 計測と負荷時 ping 差分 (bufferbloat delta)、TCP 再送数をまとめて JSON 出力
- `rollback_to_baseline.ps1`: DNS / MTU / メトリック / TCP / 電源プラン / NIC 設定を既定値へ復元

## 実測例 (Windows 11 有線環境)

ベースライン (`iter0`) と調整後 (`iter10`: IPv4 MTU 1460、Cloudflare DNS、TCP/NIC 調整) の比較例:

| 指標 | ベースライン | 調整後 |
|---|---:|---:|
| 下りスループット (25MB) | 358.05 Mbps | 473.43 Mbps |
| 上りスループット (5MB) | 26.72 Mbps | 32.72 Mbps |
| Google IPv6 TTFB | 275.0 ms | 189.1 ms |
| 負荷時 ping 増分 (bufferbloat) | 0.0 ms | +0.083 ms |

## 使い方

```powershell
# 1. ベースライン設定の保存
.\backup_baseline.ps1

# 2. 計測 (例: before / after)
.\net_bench.ps1 -Label before
# 設定変更後に再計測
.\net_bench.ps1 -Label after

# 3. 戻したい場合 (管理者 PowerShell で実行)
.\rollback_to_baseline.ps1
```
