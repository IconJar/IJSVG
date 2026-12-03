//
//  IJSVGPaint.m
//  IJSVG
//
//  Created by Curtis Hard on 01/10/2026.
//  Copyright © 2026 Curtis Hard. All rights reserved.
//

#import <IJSVG/IJSVGColorNode.h>
#import <IJSVG/IJSVGMask.h>
#import <IJSVG/IJSVGText.h>
#import <IJSVG/IJSVGUtils.h>
#import <IJSVGCancellation.h>
#import <IJSVGFilterPaint.h>
#import <IJSVGGradientPaint.h>
#import <IJSVGGroupPaint.h>
#import <IJSVGImagePaint.h>
#import <IJSVGPaint.h>
#import <IJSVGPatternPaint.h>
#import <IJSVGRectPaint.h>
#import <IJSVGRootPaint.h>
#import <IJSVGShapePaint.h>
#import <IJSVGStrokePaint.h>
#import <IJSVGTransformPaint.h>

CGRect IJSVGPaintGetBoundingBoxBounds(IJSVGPaint* paint)
{
    return (CGRect) { .origin = CGPointZero, .size = paint.boundingBox.size };
}

// Cache entries own only pixels, never the paint graph. A new graph gets a new
// key, size, scale, placement and quality changes replace that key snapshot.
@interface IJSVGMaskCachedImage : NSObject
@property (nonatomic, assign) CGImageRef image;
@property (nonatomic, assign) CGSize size;
@property (nonatomic, assign) CGRect bounds;
@property (nonatomic, assign) CGFloat scale;
@property (nonatomic, assign) IJSVGRenderQuality quality;
@end

@implementation IJSVGMaskCachedImage

- (void)dealloc
{
    CGImageRelease(_image);
}

@end

static NSCache<NSObject*, IJSVGMaskCachedImage*>* IJSVGMaskImageCache(void)
{
    static NSCache* cache;
    static dispatch_once_t token;
    dispatch_once(&token, ^{
        cache = [[NSCache alloc] init];
        cache.countLimit = 128;
        cache.totalCostLimit = 16 * 1024 * 1024;
    });
    return cache;
}

@interface IJSVGPaint () {
    NSObject* _maskCacheKey;
}

@end

IJSVGPaint* IJSVGCreateBuiltInPaint(IJSVGBuiltInPaintKind kind)
{
    IJSVGPaint* paint = nil;
    switch (kind) {
        case IJSVGBuiltInPaintBase:
            paint = [[IJSVGPaint alloc] init];
            break;
        case IJSVGBuiltInPaintGroup:
            paint = [[IJSVGGroupPaint alloc] init];
            break;
        case IJSVGBuiltInPaintTransform:
            paint = [[IJSVGTransformPaint alloc] init];
            break;
        case IJSVGBuiltInPaintShape:
            paint = [[IJSVGShapePaint alloc] init];
            break;
        case IJSVGBuiltInPaintRect:
            paint = [[IJSVGRectPaint alloc] init];
            break;
        case IJSVGBuiltInPaintStroke:
            paint = [[IJSVGStrokePaint alloc] init];
            break;
        case IJSVGBuiltInPaintRoot:
            paint = [[IJSVGRootPaint alloc] init];
            break;
        case IJSVGBuiltInPaintGradient:
            paint = [[IJSVGGradientPaint alloc] init];
            break;
        case IJSVGBuiltInPaintPattern:
            paint = [[IJSVGPatternPaint alloc] init];
            break;
        case IJSVGBuiltInPaintImage:
            paint = [[IJSVGImagePaint alloc] init];
            break;
        default:
            return nil;
    }
    paint->_builtInPaintKind = kind;
    return paint;
}

@implementation IJSVGPaint

// Allocation already supplies the class. A static identity
// comparison here avoids object class queries in parsing and drawing, while
// subclasses keep the general implementation.
+ (instancetype)allocWithZone:(NSZone*)zone
{
    IJSVGPaint* instance = [super allocWithZone:zone];
    if (self == IJSVGPaint.class) {
        instance->_builtInPaintKind = IJSVGBuiltInPaintBase;
    }
    return instance;
}

@synthesize frame = _frame;

- (IJSVGPaintTraits)paintTraits
{
    return IJSVGPaintTraitNone;
}

+ (instancetype)paint
{
    return [[self alloc] init];
}

- (instancetype)init
{
    if ((self = [super init]) != nil) {
        _opacity = 1.f;
        _backingScaleFactor = 1.f;
        _affineTransform = CGAffineTransformIdentity;
        _boundingBox = CGRectNull;
        _outerBoundingBox = CGRectNull;
        _maskingSourceBounds = CGRectNull;
        _children = @[];
    }
    return self;
}

- (IJSVGPaint*)copyForMarker
{
    IJSVGBuiltInPaintKind kind = _builtInPaintKind;
    if ((kind < IJSVGBuiltInPaintBase || kind > IJSVGBuiltInPaintStroke) || _maskPaint != nil || _clipPaints.count != 0 || _sourceNode.clipPath != nil || (_sourceNode.nodeTraits & IJSVGNodeTypeTraitText) != 0 || (_sourceNode != nil && !CGRectIsNull(_sourceNode.backgroundRect))) {
        return nil;
    }
    NSArray<IJSVGPaint*>* children = @[];
    if (_children.count == 1) {
        IJSVGPaint* child = [_children.firstObject copyForMarker];
        if (child == nil) {
            return nil;
        }
        children = @[ child ];
    } else if (_children.count > 1) {
        NSMutableArray<IJSVGPaint*>* copies = [[NSMutableArray alloc] initWithCapacity:_children.count];
        for (IJSVGPaint* child in _children) {
            IJSVGPaint* copy = [child copyForMarker];
            if (copy == nil) {
                return nil;
            }
            [copies addObject:copy];
        }
        children = copies.copy;
    }

    IJSVGPaint* copy = IJSVGCreateBuiltInPaint(kind);
    copy->_sourceNode = _sourceNode;
    copy->_viewPort = _viewPort;
    copy->_frame = _frame;
    copy->_boundingBox = _boundingBox;
    copy->_outerBoundingBox = _outerBoundingBox;
    copy->_affineTransform = _affineTransform;
    copy->_clipRule = _clipRule;
    copy->_fillRule = _fillRule;
    copy->_maskingSourceBounds = _maskingSourceBounds;
    copy->_maskingBoundingBox = _maskingBoundingBox;
    copy->_maskingClippingRect = _maskingClippingRect;
    copy->_clippingBoundingBox = _clippingBoundingBox;
    copy->_clippingTransform = _clippingTransform;
    copy->_opacity = _opacity;
    copy->_hidden = _hidden;
    copy->_hiddenByVisibility = _hiddenByVisibility;
    copy->_blendingMode = _blendingMode;
    copy->_isolated = _isolated;
    copy->_backingScaleFactor = _backingScaleFactor;
    copy->_contextPaintOwner = _contextPaintOwner;
    copy->_renderQuality = _renderQuality;
    copy->_shapeRendering = _shapeRendering;
    copy->_imageRendering = _imageRendering;
    copy.clipPath = _clipPath;
    copy.children = children;
    return copy;
}

- (void)dealloc
{
    CGPathRelease(_clipPath);
    if (_maskCacheKey != nil) {
        [IJSVGMaskImageCache() removeObjectForKey:_maskCacheKey];
    }
}

- (void)prepareMaskCaching
{
    if (_maskCacheKey != nil) {
        [IJSVGMaskImageCache() removeObjectForKey:_maskCacheKey];
        _maskCacheKey = nil;
    }

    // Filters can read the destination or another SVG, patterns can contain
    // those dependencies too. Keep their existing per draw behavior.
    NSMutableArray<IJSVGPaint*>* pending = [NSMutableArray arrayWithObject:self];
    NSMutableSet<IJSVGPaint*>* visited = [[NSMutableSet alloc] init];
    while (pending.count != 0) {
        IJSVGPaint* paint = pending.lastObject;
        [pending removeLastObject];
        if ([visited containsObject:paint]) {
            continue;
        }
        [visited addObject:paint];
        if ((paint.paintTraits & (IJSVGPaintTraitFilter | IJSVGPaintTraitPattern)) != 0 || (paint.sourceNode != nil && !CGRectIsNull(paint.sourceNode.backgroundRect))) {
            return;
        }
        [pending addObjectsFromArray:paint.children];
        if (paint.maskPaint != nil) {
            [pending addObject:paint.maskPaint];
        }
    }
    _maskCacheKey = [[NSObject alloc] init];
}

- (void)setClipPath:(CGPathRef)path
{
    if (path == _clipPath) {
        return;
    }
    CGPathRelease(_clipPath);
    _clipPath = CGPathRetain(path);
}

- (CGRect)bounds
{
    return (CGRect) { .origin = CGPointZero, .size = _frame.size };
}

- (CGRect)frame
{
    CGAffineTransform transform = CGAffineTransformMakeTranslation(CGRectGetMidX(_frame), CGRectGetMidY(_frame));
    transform = CGAffineTransformConcat(_affineTransform, transform);
    return CGRectApplyAffineTransform(CGRectMake(-_frame.size.width * .5f, -_frame.size.height * .5f, _frame.size.width, _frame.size.height), transform);
}

// Uses the stored frame because the public frame already includes the
// transform.
- (CGAffineTransform)placementTransform
{
    CGAffineTransform placement = CGAffineTransformMakeTranslation(CGRectGetMidX(_frame), CGRectGetMidY(_frame));
    placement = CGAffineTransformConcat(_affineTransform, placement);
    return CGAffineTransformConcat(CGAffineTransformMakeTranslation(-_frame.size.width / 2.f, -_frame.size.height / 2.f), placement);
}

- (void)setFrame:(CGRect)frame
{
    // Mask placement adjusts the origin of a paint in parent space. Preserve the
    // underlying geometry when that paint already carries a transform.
    // Untransformed paints can accept the frame directly. Their current frame
    // is otherwise calculated and discarded for every assignment.
    if (CGAffineTransformIsIdentity(_affineTransform)) {
        _frame = frame;
        return;
    }
    CGRect currentFrame = self.frame;
    if (CGSizeEqualToSize(frame.size, currentFrame.size)) {
        _frame.origin.x += frame.origin.x - currentFrame.origin.x;
        _frame.origin.y += frame.origin.y - currentFrame.origin.y;
    } else {
        _frame = frame;
    }
}

- (CGRect)boundingBox
{
    return CGRectIsNull(_boundingBox) ? self.frame : _boundingBox;
}

- (CGRect)outerBoundingBox
{
    return CGRectIsNull(_outerBoundingBox) ? self.frame : _outerBoundingBox;
}

- (CGRect)innerBoundingBox
{
    return (CGRect) { .origin = CGPointZero, .size = self.outerBoundingBox.size };
}

- (IJSVGPaint*)referencingPaint
{
    return _referencingPaint ?: _parentPaint;
}

- (BOOL)treatImplicitOriginAsTransform
{
    return YES;
}

- (void)setChildren:(NSArray<IJSVGPaint*>*)children
{
    for (IJSVGPaint* child in _children) {
        if (child.parentPaint == self) {
            child.parentPaint = nil;
        }
    }
    _children = children.copy;
    for (IJSVGPaint* child in _children) {
        child.parentPaint = self;
    }
}

- (void)addChild:(IJSVGPaint*)paint
{
    self.children = [self.children arrayByAddingObject:paint];
}

+ (IJSVGPaintFillType)fillTypeForFill:(IJSVGNode*)fill
{
    if ((fill.nodeTraits & IJSVGNodeTypeTraitColor) != 0) {
        return IJSVGPaintFillTypeColor;
    }
    if ((fill.nodeTraits & IJSVGNodeTypeTraitGradient) != 0) {
        return IJSVGPaintFillTypeGradient;
    }
    if ((fill.nodeTraits & IJSVGNodeTypeTraitPattern) != 0) {
        return IJSVGPaintFillTypePattern;
    }
    return IJSVGPaintFillTypeUnknown;
}

+ (CGRect)calculateFrameForChildren:(NSArray<IJSVGPaint*>*)children
{
    CGRect rect = CGRectNull;
    for (IJSVGPaint* child in children) {
        CGRect bounds = child.outerBoundingBox;
        if ((child.paintTraits & IJSVGPaintTraitTransform) != 0) {
            bounds = CGRectApplyAffineTransform([self calculateFrameForChildren:child.children], child.affineTransform);
        }
        rect = CGRectUnion(rect, bounds);
    }
    return rect;
}

+ (CGRect)calculateBoundingBoxForChildren:(NSArray<IJSVGPaint*>*)children
{
    CGRect rect = CGRectNull;
    for (IJSVGPaint* child in children) {
        CGRect bounds = child.boundingBox;
        if ((child.paintTraits & IJSVGPaintTraitTransform) != 0) {
            bounds = CGRectApplyAffineTransform([self calculateBoundingBoxForChildren:child.children], child.affineTransform);
        }
        rect = CGRectUnion(rect, bounds);
    }
    return rect;
}

+ (CGAffineTransform)userSpaceTransformForPaint:(IJSVGPaint*)paint
{
    return CGAffineTransformMakeTranslation(-paint.outerBoundingBox.origin.x, -paint.outerBoundingBox.origin.y);
}

+ (IJSVGPaint*)rootPaintForPaint:(IJSVGPaint*)paint
{
    IJSVGPaint* parent = paint.referencingPaint;
    while (parent.referencingPaint != nil && (parent.paintTraits & IJSVGPaintTraitRoot) == 0) {
        parent = parent.referencingPaint;
    }
    return parent;
}

+ (void)setBackingScaleFactor:(CGFloat)scale renderQuality:(IJSVGRenderQuality)quality recursivelyToPaint:(IJSVGPaint*)paint
{
    paint.backingScaleFactor = scale;
    paint.renderQuality = quality;
    for (IJSVGPaint* child in paint.children) {
        [self setBackingScaleFactor:scale renderQuality:quality recursivelyToPaint:child];
    }
    if (paint.maskPaint != nil) {
        [self setBackingScaleFactor:scale renderQuality:quality recursivelyToPaint:paint.maskPaint];
    }
    if ((paint.paintTraits & IJSVGPaintTraitPattern) != 0) {
        [self setBackingScaleFactor:scale renderQuality:quality recursivelyToPaint:((IJSVGPatternPaint*)paint).pattern];
    }
}

+ (void)renderPaint:(IJSVGPaint*)paint inContext:(CGContextRef)ctx options:(IJSVGPaintDrawingOptions)options
{
    [paint renderInContext:ctx];
}

/// Renders mask coverage in its declared interpolation space before clipping.
// Keeps incomplete mask pixels out of the shared mask cache.
+ (void)clipContextWithMask:(IJSVGPaint*)mask toPaint:(IJSVGPaint*)paint inContext:(CGContextRef)ctx drawingBlock:(dispatch_block_t)drawingBlock
{
    CGFloat scale = MAX(paint.backingScaleFactor, 1.f);
    CGAffineTransform grid = CGAffineTransformMakeScale(scale, scale);

    // Keep raster coverage separate from the geometry used to position the mask.
    CGRect sourceBounds = CGRectIsNull(mask.maskingSourceBounds) ? mask.outerBoundingBox : mask.maskingSourceBounds;

    // Clip in raster source coordinates before allocation. ClipToMask below maps
    // source pixels by this translation, the declared mask region remains the
    // final clip. This avoids giant bitmaps for mostly out of region filters.
    CGRect sourceClip = CGRectOffset(mask.maskingClippingRect, mask.outerBoundingBox.origin.x - mask.maskingBoundingBox.origin.x, mask.outerBoundingBox.origin.y - mask.maskingBoundingBox.origin.y);
    sourceBounds = CGRectIntersection(sourceBounds, sourceClip);

    // A mask only contributes inside the destination clip. Map that clip back
    // to mask source coordinates before allocating its bitmap. Keep a sampling
    // halo and the existing pixel grid so fractional mask edges remain intact.
    CGRect destinationClip = CGContextGetClipBoundingBox(ctx);

    // Filters and patterns can read a backdrop outside this clip. The mask
    // caching eligibility check already excludes those dependent subtrees.
    if (mask->_maskCacheKey != nil && !CGRectIsInfinite(destinationClip) && !CGRectIsNull(destinationClip)) {
        destinationClip = CGRectInset(destinationClip, -2.f / scale, -2.f / scale);
        destinationClip = CGRectOffset(destinationClip, mask.outerBoundingBox.origin.x - mask.maskingBoundingBox.origin.x, mask.outerBoundingBox.origin.y - mask.maskingBoundingBox.origin.y);
        sourceBounds = CGRectIntersection(sourceBounds, destinationClip);
    }
    if (CGRectIsNull(sourceBounds) || CGRectIsEmpty(sourceBounds)) {
        return;
    }
    CGRect bounds = CGRectIntegral(CGRectApplyAffineTransform(sourceBounds, grid));
    bounds = CGRectApplyAffineTransform(bounds, CGAffineTransformInvert(grid));
    CGRect frame = bounds;
    if (!IJSVGIsValidContextSize(frame.size)) {
        return;
    }
    IJSVGMaskCachedImage* cached = mask->_maskCacheKey == nil ? nil : [IJSVGMaskImageCache() objectForKey:mask->_maskCacheKey];
    CGImageRef image = NULL;
    if (cached != nil && cached.scale == scale && cached.quality == mask.renderQuality && CGSizeEqualToSize(cached.size, frame.size) && CGRectEqualToRect(cached.bounds, bounds)) {
        image = CGImageRetain(cached.image);
    } else {
        BOOL alphaMask = (mask.sourceNode.nodeTraits & IJSVGNodeTypeTraitMask) != 0 && ((IJSVGMask*)mask.sourceNode).maskType == IJSVGMaskTypeAlpha;

        // Preserve extended channels until luminance has been calculated.
        // Device gray conversion applies a profile transfer curve instead of
        // the SVG luminance coefficients and loses the declared interpolation.
        CGColorSpaceRef colorSpace = alphaMask ? IJSVGDeviceRGBColorSpace() : [IJSVGColor extendedRGBColorSpace:NO];
        CGBitmapInfo bitmapInfo = (CGBitmapInfo)kCGImageAlphaPremultipliedLast;
        if (!alphaMask) {
            bitmapInfo |= kCGBitmapFloatComponents | kCGBitmapByteOrder32Little;
        }
        CGContextRef bitmap = CGBitmapContextCreate(NULL, ceil(frame.size.width * scale), ceil(frame.size.height * scale), alphaMask ? 8 : 32, 0, colorSpace, bitmapInfo);
        if (bitmap == NULL) {
            return;
        }
        size_t stride = CGBitmapContextGetBytesPerRow(bitmap);
        size_t height = CGBitmapContextGetHeight(bitmap);
        @try {
            CGContextScaleCTM(bitmap, scale, scale);
            CGContextTranslateCTM(bitmap, -bounds.origin.x, -bounds.origin.y);
            [mask renderInContext:bitmap];
            if (IJSVGCancellationIsCancelled(IJSVGCurrentRenderCancellation)) {
                return;
            }
            if (alphaMask) {
                image = CGBitmapContextCreateImage(bitmap);
            } else {
                size_t width = CGBitmapContextGetWidth(bitmap);
                CGContextRef gray = CGBitmapContextCreate(NULL, width, height, 8, 0, IJSVGDeviceGrayColorSpace(), kCGImageAlphaNone);
                if (gray != NULL) {
                    BOOL linear = mask.sourceNode.resolvedColorInterpolation == IJSVGColorInterpolationLinearRGB;
                    const UInt8* source = CGBitmapContextGetData(bitmap);
                    UInt8* destination = CGBitmapContextGetData(gray);
                    size_t grayStride = CGBitmapContextGetBytesPerRow(gray);
                    for (size_t y = 0; y < height; y++) {
                        if (IJSVGCancellationIsCancelled(IJSVGCurrentRenderCancellation)) {
                            break;
                        }
                        const float* row = (const float*)(source + y * stride);
                        for (size_t x = 0; x < width; x++) {
                            const float* pixel = row + x * 4;
                            double alpha = pixel[3];
                            double luminance = 0;
                            const double weights[] = { .2125, .7154, .0721 };
                            for (NSUInteger channel = 0; channel < 3; channel++) {
                                double value = alpha > 0 ? pixel[channel] / alpha : 0;
                                if (linear) {
                                    double magnitude = fabs(value);
                                    value = copysign(magnitude <= .04045 ? magnitude / 12.92 : pow((magnitude + .055) / 1.055, 2.4), value);
                                }
                                luminance += weights[channel] * value;
                            }
                            double coverage = fmin(1, fmax(0, luminance)) * alpha;
                            destination[y * grayStride + x] = (UInt8)lrint(fmin(1, fmax(0, coverage)) * 255);
                        }
                    }
                    image = IJSVGCancellationIsCancelled(IJSVGCurrentRenderCancellation) ? NULL : CGBitmapContextCreateImage(gray);
                    stride = grayStride;
                    CGContextRelease(gray);
                }
            }
        } @finally {
            CGContextRelease(bitmap);
        }
        if (image == NULL) {
            return;
        }
        if (mask->_maskCacheKey != nil) {
            // Keep at most one size per mask and avoid retaining large export
            // surfaces. Quartz still renders those at their requested scale.
            [IJSVGMaskImageCache() removeObjectForKey:mask->_maskCacheKey];
            if (height != 0 && stride <= (4 * 1024 * 1024) / height) {
                cached = [[IJSVGMaskCachedImage alloc] init];
                cached.image = CGImageRetain(image);
                cached.size = frame.size;
                cached.bounds = bounds;
                cached.scale = scale;
                cached.quality = mask.renderQuality;
                [IJSVGMaskImageCache() setObject:cached forKey:mask->_maskCacheKey cost:stride * height];
            }
        }
    }
    CGContextSaveGState(ctx);
    CGContextClipToRect(ctx, mask.maskingClippingRect);
    CGRect maskBounds = mask.maskingBoundingBox;
    maskBounds.origin.x += bounds.origin.x - mask.outerBoundingBox.origin.x;
    maskBounds.origin.y += bounds.origin.y - mask.outerBoundingBox.origin.y;
    maskBounds.size.width = CGImageGetWidth(image) / scale;
    maskBounds.size.height = CGImageGetHeight(image) / scale;
    CGContextClipToMask(ctx, maskBounds, image);
    drawingBlock();
    CGContextRestoreGState(ctx);
    CGImageRelease(image);
}

- (CGRect)transparencyBounds
{
    CGRect rect = CGRectNull;
    for (IJSVGPaint* child in self.children) {
        CGRect bounds = child.transparencyBounds;
        if (CGRectIsInfinite(bounds)) {
            return CGRectInfinite;
        }
        CGAffineTransform transform = CGAffineTransformMakeTranslation(CGRectGetMidX(child->_frame), CGRectGetMidY(child->_frame));
        transform = CGAffineTransformConcat(child.affineTransform, transform);
        bounds = CGRectOffset(bounds, -child->_frame.size.width * .5f, -child->_frame.size.height * .5f);
        rect = CGRectUnion(rect, CGRectApplyAffineTransform(bounds, transform));
    }
    return rect;
}

// Checks root and resource entry points before changing graphics state.
- (void)renderInContext:(CGContextRef)ctx
{
    if (IJSVGCancellationIsCancelled(IJSVGCurrentRenderCancellation)) {
        return;
    }
    [self renderInContext:ctx applyingPlacement:NO];
}

// Callers check cancellation before entering the placement scope.
- (void)renderInContext:(CGContextRef)ctx applyingPlacement:(BOOL)applyingPlacement
{
    if (_hidden || _opacity == 0.f || (_clipPath != NULL && CGPathIsEmpty(_clipPath)) || ![IJSVGFilterPaint shouldRenderPaintDuringCollection:self]) {
        return;
    }

    // Structural groups contribute no drawing state. Their children save and
    // restore their own state, so avoid a Quartz state stack entry per wrapper.
    // Restrict placement to an actual zero frame to preserve floating point
    // rounding for translated or centred geometry.
    if (_builtInPaintKind == IJSVGBuiltInPaintGroup && _opacity == 1.f && !_isolated && _blendingMode == kCGBlendModeNormal && _clipPath == NULL && _maskPaint == nil && _clipPaints.count == 0 && (_sourceNode == nil || CGRectIsNull(_sourceNode.backgroundRect)) && (!applyingPlacement || (CGRectEqualToRect(_frame, CGRectZero) && CGAffineTransformIsIdentity(_affineTransform)))) {
        [self drawContentsInContext:ctx];
        return;
    }
    CGContextSaveGState(ctx);
    @try {
        if (applyingPlacement) {
            CGContextTranslateCTM(ctx, CGRectGetMidX(_frame), CGRectGetMidY(_frame));
            CGContextConcatCTM(ctx, _affineTransform);
            CGContextTranslateCTM(ctx, -_frame.size.width * .5f, -_frame.size.height * .5f);
        }
        if (_shapeRendering != IJSVGShapeRenderingUnspecified) {
            CGContextSetShouldAntialias(ctx, _shapeRendering != IJSVGShapeRenderingCrispEdges && _shapeRendering != IJSVGShapeRenderingOptimizeSpeed);
        }
        if (_clipPath != NULL) {
            CGContextAddPath(ctx, _clipPath);
            if (_clipRule == IJSVGWindingRuleEvenOdd) {
                CGContextEOClip(ctx);
            } else {
                CGContextClip(ctx);
            }
        }

        // Stop before allocating masks, filter sources or transparency layers.
        // Query after placement and clipping, geometry alone cannot cull effects
        // such as floods and blurs that paint outside their source paths.
        BOOL allocatesEffects = _clipPath != NULL || _maskPaint != nil || _opacity != 1.f || _isolated || _blendingMode != kCGBlendModeNormal || (self.paintTraits & IJSVGPaintTraitFilter) != 0;
        if (allocatesEffects && (IJSVGCancellationIsCancelled(IJSVGCurrentRenderCancellation) || CGRectIsEmpty(CGContextGetClipBoundingBox(ctx)))) {
            return;
        }
        CGContextSetBlendMode(ctx, _blendingMode);
        if (_maskPaint != nil) {
            [IJSVGPaint clipContextWithMask:_maskPaint
                                    toPaint:self
                                  inContext:ctx
                               drawingBlock:^{
                                   [self performRenderInContext:ctx];
                               }];
        } else {
            [self performRenderInContext:ctx];
        }
    } @finally {
        CGContextRestoreGState(ctx);
    }
}

- (void)performRenderInContext:(CGContextRef)ctx
{
    // Composite the group completed contents once, children set their own blend
    // modes.
    BOOL isolated = (_isolated || _opacity != 1.f || _blendingMode != kCGBlendModeNormal) && _children.count != 0;
    if (_opacity != 1.f) {
        CGContextSetAlpha(ctx, _opacity);
    }
    if (isolated) {
        CGRect bounds = self.transparencyBounds;
        if (!CGRectIsNull(bounds) && !CGRectIsInfinite(bounds)) {
            // Keep antialiasing coverage around the surface at any zoom level.
            CGAffineTransform transform = CGContextGetCTM(ctx);
            CGFloat scale = MIN(hypot(transform.a, transform.b), hypot(transform.c, transform.d));
            if (scale > 0.f) {
                CGContextClipToRect(ctx, CGRectInset(bounds, -2.f / scale, -2.f / scale));
            }
        }
        CGContextBeginTransparencyLayer(ctx, NULL);
    }
    [self drawContentsInContext:ctx];
    if (isolated) {
        CGContextEndTransparencyLayer(ctx);
    }
}

// Leaves enclosing graphics and transparency scopes to unwind normally.
- (void)drawContentsInContext:(CGContextRef)ctx
{
    [self drawInContext:ctx];

    // Resolve thread storage once per sibling list, not once per child.
    const atomic_bool* cancellation = IJSVGCurrentRenderCancellation;
    for (IJSVGPaint* child in _children) {
        if (IJSVGCancellationIsCancelled(cancellation)) {
            break;
        }
        [child renderInContext:ctx applyingPlacement:YES];
    }
}

- (void)drawInContext:(CGContextRef)ctx
{
}

@end
