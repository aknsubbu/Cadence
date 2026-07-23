//
//  Cadence-Bridging-Header.h
//  Cadence
//
//  Objective-C / C bridging header — exposes hand-vendored C to the app's Swift.
//  Keep this minimal: only import shim headers that themselves avoid pulling in
//  SQLite headers, so the SQLite extension macros never leak into Swift interop.
//

#import "Services/AI/Vendor/CadenceSqliteVec.h"
