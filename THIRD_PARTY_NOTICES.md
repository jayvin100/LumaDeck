# LumaDeck licensing and credits

LumaDeck's original application code is licensed under the **GNU Affero General Public License, version 3 only**. Its contributors grant the same additional permission for OpenSSL under section 7, subject to the same source condition, as the one reproduced at the end of [COPYING](COPYING). This grant covers only their own contributions. LumaDeck comes without warranty to the extent permitted by law. You may copy, modify and convey it under those terms. All third-party software, shaders and model parameters retain their own authorship and notices.

## Streaming dependencies

[Chiaki and chiaki-ng](https://github.com/chiaki-ng/chiaki-ng/tree/f30da0aaeb96fc0026cc03683153f682352e7d7c) contributors include Florian Märkl and Street Pea. LumaDeck builds libchiaki from v1.10.1, commit `f30da0aaeb96fc0026cc03683153f682352e7d7c`. Its source headers use `LicenseRef-AGPL-3.0-only-OpenSSL`. [COPYING](COPYING) reproduces the upstream terms verbatim. The bitstream reader also uses Christian König's [AMD header](Licenses/chiaki-vl_rbsp.txt), © 2013 Advanced Micro Devices, Inc., under an MIT-style permission.

On 2026-12-13 LumaDeck changed one cancellation branch in its private build copy of `lib/src/streamconnection.c`. The change in [Scripts/deps.sh](Scripts/deps.sh) routes handshake cancellation through the congestion-control join before Takion teardown. A second [local change](Scripts/audio-recovery.patch) in `lib/src/audioreceiver.c` offers older redundant audio units to the receiver before newer source units can trigger concealment. Haptics keep their original order. The upstream checkout stays untouched.

The [transport patch](Scripts/transport-feedback.patch) of 2026-12-13 changes `lib/src/audioreceiver.c`, `lib/src/packetstats.c` and `lib/include/chiaki/packetstats.h` to count unique audio datagrams under the congestion reporter’s lock. It also changes `lib/src/takion.c` and adds `lib/src/takion_rcvbuf.h` for a best-effort larger local macOS receive queue. The advertised receive window stays the same.

The [receive timing patch](Scripts/receive-timing.patch) of 2026-12-13 adds a private header and instruments the isolated copies of `lib/src/takion.c`, `streamconnection.c` and `videoreceiver.c`. It measures time in the receive queue, time to assemble a delivered picture, recovery outcomes and available connection quality fields. It does not change packet ordering, recovery or congestion policy.

The [PSN lifecycle patch](Scripts/psn-lifetime.patch) of 2026-12-14 changes the private copies of `lib/include/chiaki/session.h`, `lib/src/session.c` and `lib/src/remote/holepunch.c`. It checks the paired console during remote registration, handles worker and data setup failures, releases the state mutex during registration join and data negotiation, and signals stop during data setup. It tracks pending discovery joins, clears a failed gateway allocation and frees the PSN session and its stop mutex at finalization. The native app has no live PSN sign-in.

The [PSN device patch](Scripts/psn-devices.patch) of 2026-12-14 modifies those three files and `lib/include/chiaki/remote/holepunch.h`. It adds a cancellable PS5 query, bounds list and field sizes, checks device identities, distinguishes a confirmed registration mismatch and updates allocation and authorization-header cleanup. [Scripts/deps.sh](Scripts/deps.sh) checks the combined source digests. The [native control bridge](Sources/CTransport/PSNConnection.h) follows the order of operations used by chiaki-ng. No Qt login implementation or application credential is included.

The [PSN control patch](Scripts/psn-control.patch) of 2026-12-14 modifies the private copies of `lib/src/session.c`, `lib/src/takion.c`, `lib/src/remote/holepunch.c` and `lib/include/chiaki/remote/holepunch.h`. It adapts changes proposed in chiaki-ng [#900](https://github.com/chiaki-ng/chiaki-ng/pull/900), [#901](https://github.com/chiaki-ng/chiaki-ng/pull/901) and [#950](https://github.com/chiaki-ng/chiaki-ng/pull/950) under the existing libchiaki license. It balances notification locks, releases pending offers and unclaimed sockets, initializes event cleanup earlier, propagates identity errors, handles longer UTF-8 labels and skips diagnostic session requests for a silent logger. The upstream revision remains pinned.

The parent commit selects these submodules. Exact Git objects take precedence over release labels.

| Dependency | Source revision | Authors and terms |
| --- | --- | --- |
| nanopb 0.4.9.2 | [160d4f09](https://github.com/nanopb/nanopb/tree/160d4f09e5fabb2b66aa2dea32d4f38ace2c4b3f) | Petteri Aimonen, [zlib](Licenses/nanopb.txt) |
| Jerasure 2.0 | [505ccb4b](https://github.com/streetpea/jerasure/tree/505ccb4bc69eee8d7ea40a6089a056b99671134f) | James S. Plank and Kevin Greenan, [BSD-3-Clause](Licenses/jerasure.txt) and [2014 source notices](Licenses/jerasure-sources.txt) |
| GF-Complete | [fa54a467](https://github.com/streetpea/gf-complete/tree/fa54a4670a5705c84abf6c24b92b0cd479625478) | James S. Plank, Ethan L. Miller, Kevin M. Greenan, Benjamin A. Arnold, John A. Burnum, Adam W. Disney and Allen C. McBride, [BSD-3-Clause](Licenses/gf-complete.txt) |
| libcurl 8.11.1 | [75a2079d](https://github.com/curl/curl/tree/75a2079d5c28debb2eaa848ca9430f1fe0d7844c) | Daniel Stenberg and contributors, [curl license](Licenses/curl.txt). [ISC and BSD notices](Licenses/curl-components.txt) also cover optional source files. |

The native build checks these Homebrew versions. The included texts come from the corresponding installed packages.

| Component | Authors and terms |
| --- | --- |
| OpenSSL 3.5.10 | © 1998–2026 [The OpenSSL Project Authors](Licenses/openssl-authors.md), © 1995–1998 Eric A. Young and Tim J. Hudson. [Apache-2.0](Licenses/openssl.txt) applies to [OpenSSL 3](https://openssl-library.org/source/license/index.html). |
| Opus 1.6.1 | Xiph.Org, Skype Limited, Octasic, Jean-Marc Valin, Timothy B. Terriberry, CSIRO, Gregory Maxwell, Mark Borgerding, Erik de Castro Lopo, Mozilla and Amazon. [BSD-3-Clause and patent references](Licenses/opus.txt). |
| json-c 0.19 | Eric Haszlakiewicz and Metaparadigm Pte Ltd, [MIT](Licenses/json-c.txt) |
| libevent 2.1.13_1 | Niels Provos, Nick Mathewson and others, [BSD-3-Clause and component notices](Licenses/libevent.txt) |
| MiniUPnPc 2.3.5 | Thomas Bernard, [BSD-3-Clause](Licenses/miniupnpc.txt) |

The protobuf compiler and Python protobuf package generate build inputs. FFmpeg and x265 generate test footage. These tools run separately from the application. The system supplies Apple frameworks and zlib.

## Away from Home

The 2026-12-14 [connection patch](Scripts/away.patch) adds optional per-session socket creation to the isolated libchiaki session and Takion headers and session, control, Senkusha, stream connection and Takion sources. The default transport stays available for local play.

The [link patch](Scripts/link.patch) of 2026-12-14 adds an optional interface binding to the same isolated copies: the session and Takion headers and the session, control, Senkusha, stream connection and Takion sources. A nonzero interface keeps the session request, control and stream sockets on it. LumaDeck sets it only when the system would route an on-link console elsewhere. The upstream revision remains pinned.

The statically linked [Away](Away) transport uses [wireguard-go](https://git.zx2c4.com/wireguard-go/) at b3bc704ef0ee, © 2017–2025 WireGuard LLC, [MIT](Licenses/wireguard-go.txt), with [gVisor](https://gvisor.dev/) at 39ed1f5ac29c, © The gVisor Authors, [Apache 2.0](Licenses/gvisor.txt). It also includes Google [BTree](Licenses/btree.txt) v1.1.2. The [Go runtime and standard library](Licenses/go.txt) use Go 1.26.12, [patents](Licenses/go-patents.txt). Additional Go components are [crypto](Licenses/go-crypto.txt), [net](Licenses/go-net.txt), [sys](Licenses/go-sys.txt) and [time](Licenses/go-time.txt). See [module versions](Away/go.mod) and [checksums](Away/go.sum). No system VPN or driver is installed.

The 2026-12-14 [build addition](Scripts/wireguard-status.go) adds a handshake completion check to the pinned wireguard-go device package. The upstream module cache is unchanged.

## Neural upscaling

**LumaDeck uses FSRCNNX x2 8-0-4-1 and 16-0-4-1, © 2017–2021 igv, under LGPL-3.0-or-later.** This covers the [upstream GLSL shaders and weights](https://github.com/chiaki-ng/chiaki-ng/tree/f30da0aaeb96fc0026cc03683153f682352e7d7c/gui/res/shaders) and their Metal and experimental Core ML translations. The 2026-12-13 adaptation combines operations into six compute kernels and adds selective dispatch using exact luma comparisons. The experimental Winograd translations in `Experiments/Dense` and the 16-channel shader generated by [Experiments/Cooperative](Experiments/Cooperative/generate.py) use the same parameters and retain the same notices. The 2026-12-13 cooperative variant shares input samples between threads in each tile. The [strip experiment](Experiments/Strips/Strips.swift) offsets extraction and reconstruction across 64-row strips with the same model parameters and notices. The repository includes the original sources in `Experiments/Neural/Models` and the translator in `Experiments/Neural/generate.py`. Run `Scripts/neural.sh` to regenerate the Metal sources. The Neural resource directory contains the change notice, GNU GPL v3 and GNU LGPL v3 texts alongside those sources.

## Offline learning tools

The [synthetic teaching set](Experiments/Tutor/README.md) uses the same FSRCNNX source and notices. The hybrid experiment runs the 16-channel translation with its own motion policy. The packed network and directional filters are fitted locally to synthetic teacher outputs. Neither generated samples nor fitted coefficients are tracked or installed. NumPy 2.5.5, MLX 0.32.5 and mlx-metal 0.32.5 are separate development tools in an ignored virtual environment. Retain upstream notices with the corresponding artifacts and review terms before any redistribution.

## Conditions to preserve

For private use, retain this inventory, the license texts and the source revisions with the build. Before conveying a copy to another person, review the included terms for the actual build.

- Under [AGPL v3](https://spdx.org/licenses/AGPL-3.0-only.html) sections 4–6, keep legal notices, identify changes and dates, license the covered combined work accordingly and supply complete Corresponding Source for binaries by a permitted method. Include build and installation scripts, source for the OpenSSL portions used under the additional permission and installation information where required. A private repository alone does not give recipients access. Under section 13, if users interact remotely over a network with a modified version that supports this, prominently offer them its Corresponding Source at no charge.
- Keep the shader notices and both GNU license texts. Permit modification and reverse engineering for debugging shader modifications. For a combined work, follow [LGPL v3 section 4](https://spdx.org/licenses/LGPL-3.0-or-later.html), including the required notices and either appropriate source and application code for recombination or a qualifying shared-library mechanism. Include applicable installation information.
- Reproduce permissive-license copyright notices, conditions and disclaimers with copies. Observe restrictions on promotion and endorsement. Retain nanopb's notice, credit its origin accurately and mark altered sources. Follow [Apache-2.0 section 4](https://www.apache.org/licenses/LICENSE-2.0) for OpenSSL, including the license, applicable attributions and NOTICE material, and prominent notices on modified files.
