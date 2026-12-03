//
//  IJSVGRendering.m
//  IJSVG
//
//  Created by Curtis Hard on 14/03/2019.
//  Copyright © 2019 Curtis Hard. All rights reserved.
//

#import <IJSVG/IJSVGRendering.h>
#import <IJSVGCancellation.h>

_Thread_local const atomic_bool* IJSVGCurrentRenderCancellation = NULL;

@interface IJSVGCancellationToken () {
    atomic_bool _cancelled;
}
@end

@implementation IJSVGCancellationToken

// Initializes a fresh token without sharing mutable state with another task.
- (instancetype)init
{
    if ((self = [super init]) != nil) {
        atomic_init(&_cancelled, false);
    }
    return self;
}

// Signals cancellation without waiting for the worker.
- (void)cancel
{
    atomic_store_explicit(&_cancelled, true, memory_order_relaxed);
}

// Exposes cancellation to callers outside the C traversal loops.
- (BOOL)isCancelled
{
    return IJSVGCancellationIsCancelled(&_cancelled);
}

// Borrows storage that remains valid while the token is retained.
- (const atomic_bool*)cancellationFlag
{
    return &_cancelled;
}
@end

const CGFloat IJSVGDefaultFontSize = 16.f;

@implementation IJSVGRenderingOptions

// Preserves the rendering defaults used by existing SVG clients.
- (instancetype)init
{
    if ((self = [super init]) != nil) {
        _filtersEnabled = YES;
        _renderQuality = kIJSVGRenderQualityFullResolution;
        _ignoreIntrinsicSize = YES;
        _defaultFontSize = IJSVGDefaultFontSize;
    }
    return self;
}

- (void)setDefaultFontSize:(CGFloat)defaultFontSize
{
    _defaultFontSize = isfinite(defaultFontSize) && defaultFontSize >= 0.f ? defaultFontSize : IJSVGDefaultFontSize;
}

// Copies settings so SVG instances never share mutable rendering options.
- (id)copyWithZone:(NSZone*)zone
{
    IJSVGRenderingOptions* options = [[self.class allocWithZone:zone] init];
    options.filtersEnabled = self.filtersEnabled;
    options.renderQuality = self.renderQuality;
    options.ignoreIntrinsicSize = self.ignoreIntrinsicSize;
    options.defaultFontSize = self.defaultFontSize;
    return options;
}

@end

@implementation IJSVGRendering

@end
