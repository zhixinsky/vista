//
//  hotd0g.h
//  Hotd0g
//
//  Derived from hotd0g (https://github.com/lostfnm/hotd0g) by Simon Münch
//  (lostfnm), GPL-3.0. The bookmark forging and the XPC handshake are the
//  original PoC's; the surface below is cut down to the one capability Drift
//  needs and the read-only facts that decide whether it still exists.
//

/*
     hotd0g - A sandbox escape for iOS 15.0 - 27.3 (RC).
     Copyright (C) 2026 Simon Münch (lostfnm)

     This program is free software: you can redistribute it and/or modify
     it under the terms of the GNU General Public License as published by
     the Free Software Foundation, either version 3 of the License, or
     (at your option) any later version.

     This program is distributed in the hope that it will be useful,
     but WITHOUT ANY WARRANTY; without even the implied warranty of
     MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
     GNU General Public License for more details.

     You should have received a copy of the GNU General Public License
     along with this program.  If not, see <https://www.gnu.org/licenses/>.
*/

#ifndef hotd0g_h
#define hotd0g_h

#import <Foundation/Foundation.h>
#include <stdint.h>

NS_ASSUME_NONNULL_BEGIN

/// Route the bridge's own lines into the app log. Optional; without it the
/// bridge stays silent apart from the dictionaries it returns.
void hd_set_logger(void (^ _Nullable logger)(NSString *line));

/// Connect to `com.apple.siri.VoiceShortcuts.xpc` and run one control call.
///
/// A reply to the control call is the only proof the harness works: without it
/// every later `resolveBookmarkData:` result means nothing. The result is
/// cached for the process, so calling this twice costs one round trip.
///
/// Keys: `ok`, `reused`, `protocolReal`, `control`, `shortcutCount`, `error`,
/// `ms`.
NSDictionary<NSString *, id> *hd_probe(void);

/// Drop the connection and everything built on it, so the next call rebuilds a
/// new one. Called by the bridge itself when a handshake fails or a handler
/// fires; exposed for the app's own "retry the channel" path.
void hd_disconnect(void);

/// Can this process reach the mach service at all, per service name?
///
/// Reports launchd's own verdict through `bootstrap_look_up`: `registered` means
/// the name exists and this process may look it up, `unknown` means no such
/// service, `not-privileged` means the sandbox refused the lookup. The numeric
/// code rides along.
/// Keys: `ok`, `services` (array of `name`, `state`, `code`).
NSDictionary<NSString *, id> *hd_reachability(void);

/// How this process was signed: bundle id, `application-identifier`, team,
/// the Siri entitlement, and whether the embedded profile carries it.
///
/// Diagnostic only — but the one thing worth reading here is `matchesBundle`: a
/// re-signed build whose bundle id does not belong to its App ID is the first
/// suspect when a system service refuses the connection. Only the identifier part
/// of the App ID is compared; `prefixDiffersTeam` reports the separate case of an
/// App ID prefix that disagrees with the signature's team, which is a pairing
/// smell rather than a refusal.
/// Keys: `bundleIdentifier`, `applicationIdentifier`, `teamIdentifier`,
/// `siriEntitlement`, `profilePresent`, `profileHasSiri`, `matchesBundle`,
/// `bundleRepeatsTeam`, `prefixDiffersTeam`, `summary`.
NSDictionary<NSString *, id> *hd_signing(void);

/// 指定系统主版本通过 Hotd0g 越权访问目标路径时是否需要 FileProvider 载体。
/// 纯版本策略函数，不建立 XPC 连接；iOS 15/16/17 无需载体，其余版本需要。
BOOL hd_carrier_required_for_major(NSInteger major);

/// 当前运行系统是否需要 FileProvider 载体。
BOOL hd_carrier_required(void);

/// 按系统版本与路径选择授权路由：
///
///  * iOS 15/16/17 的 `/private/var/mobile` 路径：解析目标自身的普通
///    bookmark，不需要 FileProvider bookmark 或 blob。
///  * 需要载体的系统：伪造 PhotosFileProvider 路径穿越 bookmark，或为
///    Library 伪造 LocalStorage `fid=<inode>` bookmark。
///  * 其他路径：使用目标普通 bookmark，要求 `lstat` 成功。
///
/// 返回的 handle 必须交给 `hd_release` 释放。报告包含 `ok`、`stage`、`path`、
/// `route`、`carrierRequired`、`resolvedPath`、`urlMatches`、`tokenClass`、
/// `tokenBytes`、`handle`、`writable`、`entries`、`before`、`after`、`ms`、`error`。
NSDictionary<NSString *, id> *hd_grant(NSString *path);

/// Release a handle `hd_grant` returned. Safe on a non-positive handle.
NSDictionary<NSString *, id> *hd_release(int64_t handle);

/// Read-only facts about a path, without any extension: `exists`, `isDir`,
/// `size`, `mode`, `uid`, `gid`, `mtime`, `inode`, `readable`, `writable`,
/// `listable`, `entries`, `errnoValue`.
NSDictionary<NSString *, id> *hd_stat(NSString *path);

/// The real path of `inode` on the volume containing `volume`, or `nil`.
///
/// `fsgetpath` turns an inode back into a path. Read-only and best effort: both
/// the escape and the store write descriptors under names the app cannot
/// enumerate, and a log line that says `fid=1234567` is worth nothing without
/// this.
NSString * _Nullable hd_path_for_inode(NSString *volume, uint64_t inode);

/// The `fp:/<blob>/<provider>/<domain>/<item>` identifier the bridge uses as
/// its carrier bookmark, or `nil` when no readable path produced one. For the
/// app log only: it names which blob the forging borrows.
NSString * _Nullable hd_carrier_identifier(void);

NS_ASSUME_NONNULL_END

#endif /* hotd0g_h */
