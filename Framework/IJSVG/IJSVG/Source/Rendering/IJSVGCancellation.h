//
//  IJSVGCancellation.h
//  IJSVG
//
//  Created by Curtis Hard on 03/12/2026.
//  Copyright © 2026 Curtis Hard. All rights reserved.
//

// Internal atomic storage shared by parsing and synchronous rendering.
#pragma once
#import <IJSVG/IJSVGRendering.h>
#import <stdatomic.h>

@interface IJSVGCancellationToken (Internal)

// The caller must retain the token while borrowing its flag.
- (const atomic_bool*)cancellationFlag;
@end

// Each render restores the previous scope, including nested renders.
extern _Thread_local const atomic_bool* IJSVGCurrentRenderCancellation;

// Cancellation publishes no other memory, so no acquire fence is required.
static inline BOOL IJSVGCancellationIsCancelled(const atomic_bool* flag)
{
    return flag != NULL && atomic_load_explicit(flag, memory_order_relaxed);
}
