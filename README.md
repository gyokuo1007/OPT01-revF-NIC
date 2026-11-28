# OPT01-revF-NIC

FPGA 82574L-compatible Gigabit NIC for the HVS "PCI+-OPT01 REV_F" board (Kintex-7 XC7K70T-FBG676-2, two SFP cages).

A home-made PCIe Gigabit Ethernet card on this Kintex-7 XC7K70T board. It presents itself as an Intel 82574L,
so the stock drivers work: Windows (`e1i68x64`, with Memory Integrity / HVCI on) and Linux (`e1000e`).
The full specification (Japanese): **https://gyokuo1007.github.io/OPT01-revF-NIC/spec.html** (source: [`docs/spec.html`](docs/spec.html)).

HVS の「PCI+-OPT01 REV_F」基板(Kintex-7 XC7K70T)で作った PCIe ギガビット Ethernet カードです。Intel 82574L として見えるので、
Windows・Linux とも標準ドライバで動きます。詳しい仕様は **https://gyokuo1007.github.io/OPT01-revF-NIC/spec.html** で読めます(元のファイルは [`docs/spec.html`](docs/spec.html))。

## 特徴
- PCIe Gen2 x4(Xilinx 7 Series Integrated Block)、DMA は読み出し・書き込みの 2 チャンネル
- 送信チェックサム・TSO のオフロード、MSI(82574 の割り込み自動マスク IAME/IAM 対応)
- SFP ケージ 2 個(自動切替)、銅線 SFP モジュール(PHY 88E1111)経由で 1000BASE-T
- カード内の小さな局(192.168.2.250): UDP エコー・状態の読み出し・LAN ケーブル診断、TCP 80 番のウェブダッシュボード
  (温度・通信量のグラフ、履歴、統計)
- 基板の DDR2(256 MB)を使ったネットワークエミュレーター(遅延・揺らぎ・ロス・速度制限・待ち行列)

実測(版 s80): Windows で下り 750〜800 / 上り 630〜870 Mbit/s、Ubuntu で下り 430 / 上り 770 Mbit/s(fast.com)。

## フォルダ
| フォルダ | 中身 |
|---|---|
| `rtl/` | 回路(Verilog)、ウェブページ(`http_page.html`)とその ROM(`e1000_page.vh`)、MIG の設定 |
| `constr/` | 制約(ピン、クロック、SFP、フラッシュ構成) |
| `scripts/` | ビルド、JTAG での読み込み、フラッシュへの書き込み、ページの ROM 生成、デバッグ用(VIO など) |
| `tools/` | PC 側の道具(状態の読み出し、ケーブル診断、エコー試験、CSV 記録、Linux 用の監視) |
| `docs/` | 仕様書 |
| `third_party/` | 外部のソースを置く場所(下記) |

## ビルド
Vivado 2020.2(xc7k70tfbg676-2)で確認しています。

1. **pcie_7x を取ってくる**: [regymm/pcie_7x](https://github.com/regymm/pcie_7x)(CERN-OHL-P-2.0)を
   `third_party/pcie_7x` に clone します。ビルドはその `src/` のファイルを使います。
   ```
   git clone https://github.com/regymm/pcie_7x third_party/pcie_7x
   ```
2. **PCIe IP の周辺ファイルを作る**: `rtl/xip/pcie_x4_support.v` と `rtl/xip/pcie_x4_pipe_clock.v` は
   Xilinx の IP の例から作られるファイルで、著作権の都合でこのリポジトリには入れていません。
   `scripts/build.tcl` の `create_ip ... pcie_x4` と同じ設定で IP を作り、「Open IP Example Design」で出てくる
   `pcie_x4_support.v` と `pcie_x4_pipe_clock.v` を `rtl/xip/` に置いてください。
3. **ビルド**(約 20 分): `vivado -mode batch -source scripts/build.tcl`
   結果は `build/` にできます。ログの `All user specified timing constraints are met` を確かめてください。
4. **試す**: `vivado -mode batch -source scripts/jtag.tcl` で FPGA に直接読み込み、PC を再起動(シャットダウンではなく)。
5. **フラッシュへ**: `scripts/mk_mcs.tcl` でイメージを作り、`scripts/prog_flash.tcl` で書き込み、電源を入れ直します。

ウェブページを変えたら `scripts/gen_page.ps1` で `rtl/e1000_page.vh` を作り直してからビルドします。

## 注意
- PCI ID は Intel 82574L(8086:10D3)を名乗ります。Intel とは関係のない個人の実験です。自己責任で使ってください。
- ほかの SFP モジュール: 1000BASE-X の「1000BASE-T」モジュールなら動く見込みです。SGMII のモジュールはリンクしません。
  詳しくは仕様書の「SFP とリンク」を見てください。
- SFP の I2C を JTAG から直接操作するデバッグ機能は、カード自身の I2C と衝突してモジュールの設定を壊したことがあるので、
  そのスクリプトは入れていません。
- `ethtool -S` の統計はほぼ 0 です(82574L の統計レジスタの多くは未実装)。割り込みの間引き(ITR)もありません。

## 謝辞
- PCIe まわりの土台に [regymm/pcie_7x](https://github.com/regymm/pcie_7x) を使っています。
- 回路・スクリプト・仕様書の作成とデバッグには Claude Code(Anthropic)を使いました。
  Developed with the help of Claude Code (Anthropic).

## ライセンス
このリポジトリの自作部分は CERN-OHL-P-2.0 です([LICENSE](LICENSE))。
`third_party/pcie_7x` は regymm/pcie_7x のライセンス(CERN-OHL-P-2.0)に従います。
