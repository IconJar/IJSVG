//
//  IJSVG.m
//  IJSVG
//
//  Created by Curtis Hard on 30/08/2014.
//  Copyright (c) 2014 Curtis Hard. All rights reserved.
//

#import <IJSVG/IJSVG.h>
#import <IJSVG/IJSVGExporter.h>
#import <IJSVG/IJSVGThreadManager.h>
#import <IJSVG/IJSVGUtils.h>
#import <IJSVGCancellation.h>
#import <IJSVGQuartzRenderer+Outlines.h>
#import <IJSVGQuartzRenderer.h>
#import <IJSVGTextFontResolver.h>

// Report bitmap failures synchronously without capturing the autoreleasing error parameter.
static CGImageRef IJSVGRasterImageFailure(NSError** error, NSString* description)
{
    if (error != NULL) {
        *error = [NSError errorWithDomain:IJSVGErrorDomain
                                     code:IJSVGErrorDrawing
                                 userInfo:@ { NSLocalizedDescriptionKey : description }];
    }
    return NULL;
}

@interface IJSVG (private)
@property (nonatomic, strong) IJSVGParser* parser;
@end

@interface IJSVG () {
    IJSVGQuartzRenderer* _quartzRenderer;
    IJSVGQuartzRenderer* _artworkRenderer;
    IJSVGRootNode* _artworkFittingRoot;
    IJSVGGroup* _artworkFittingGroup;
    NSSet<IJSVGNode*>* _nodesOutsideViewBox;
    NSSet<IJSVGNode*>* _artworkFittingHiddenNodes;
}

@end

@implementation IJSVG

// these are explicitly implemented
@synthesize title = _title;
@synthesize desc = _desc;

- (void)dealloc
{
    IJSVGThreadManager* threadManager = IJSVGThreadManager.currentManager;

    // tell the thread manager we are done with
    [threadManager remove:self];
}

+ (id)SVGNamed:(NSString*)string
{
    return [self.class SVGNamed:string error:nil];
}

+ (id)SVGNamed:(NSString*)string error:(NSError**)error
{
    NSBundle* bundle = NSBundle.mainBundle;
    NSString* str = nil;
    NSString* ext = [string pathExtension];
    if (ext == nil || ext.length == 0) {
        ext = @"svg";
    }
    if ((str = [bundle pathForResource:[string stringByDeletingPathExtension] ofType:ext]) != nil) {
        return [[self alloc] initWithFile:str error:error];
    }

    return nil;
}

+ (IJSVG*)SVGFromCGPathRef:(CGPathRef)path
{
    return [self SVGFromCGPathRef:path flipped:NO];
}

+ (IJSVG*)SVGFromCGPathRef:(CGPathRef)path flipped:(BOOL)flipped
{
    CGRect box = CGPathGetPathBoundingBox(path);
    IJSVGRootNode* rootNode = [[IJSVGRootNode alloc] init];
    rootNode.viewBox = [IJSVGUnitRect rectWithCGRect:box];
    IJSVGPath* childPath = [[IJSVGPath alloc] init];
    CGAffineTransform transform = flipped ? IJSVGPathFlippingTransform(path) : CGAffineTransformIdentity;
    CGPathAddPath(childPath.path, &transform, path);
    [rootNode addChild:childPath];
    return [[self.class alloc] initWithRootNode:rootNode];
}

- (id)initWithCGImage:(CGImageRef)image
{
    IJSVGRootNode* rootNode = [[IJSVGRootNode alloc] init];
    IJSVGImage* imageNode = [[IJSVGImage alloc] init];
    imageNode.CGImage = image;
    IJSVGUnitSize* size = [IJSVGUnitSize sizeWithCGSize:imageNode.intrinsicSize];
    IJSVGUnitRect* viewBox = [IJSVGUnitRect rectWithOrigin:IJSVGUnitPoint.zeroPoint size:size];
    imageNode.width = size.width.copy;
    imageNode.height = size.height.copy;
    rootNode.intrinsicSize = [IJSVGUnitSize sizeWithWidth:imageNode.width.copy height:imageNode.height.copy];
    rootNode.viewBox = viewBox;
    [rootNode addChild:imageNode];
    return [self initWithRootNode:rootNode];
}

- (id)initWithRootNode:(IJSVGRootNode*)rootNode
{
    if ((self = [super init]) != nil) {
        _rootNode = rootNode;
        [self _setupBasicInfoFromGroup];
        [self _setupBasicsFromAnyInitializer];
    }
    return self;
}

- (id)initWithFile:(NSString*)file
{
    return [self initWithFile:file error:nil];
}

- (id)initWithFile:(NSString*)file error:(NSError**)error
{
    return [self initWithFilePathURL:[NSURL fileURLWithPath:file isDirectory:NO] error:error];
}

- (id)initWithFilePathURL:(NSURL*)aURL
{
    return [self initWithFilePathURL:aURL error:nil];
}

// Preserves file loading without a cancellation token.
- (id)initWithFilePathURL:(NSURL*)aURL error:(NSError**)error
{
    return [self initWithFilePathURL:aURL cancellationToken:nil error:error];
}

// Installs only a complete parsed tree and reports cancellation distinctly.
- (id)initWithFilePathURL:(NSURL*)aURL cancellationToken:(IJSVGCancellationToken*)token error:(NSError**)error
{
    // create the object
    if ((self = [super init]) != nil) {
        NSError* anError = nil;

        // create the group
        IJSVGParser* parser = [[IJSVGParser alloc] initWithFileURL:aURL cancellationToken:token error:&anError];
        self.parser = parser;
        if (parser.isCancelled) {
            anError = [NSError errorWithDomain:IJSVGErrorDomain code:IJSVGErrorCancelled userInfo:nil];
        }

        [self _setupBasicInfoFromGroup];
        [self _setupBasicsFromAnyInitializer];

        // something went wrong...
        if (_rootNode == nil) {
            if (error != NULL) {
                *error = anError;
            }
            self = nil;
            return nil;
        }
    }
    return self;
}

- (id)initWithSVGData:(NSData*)data
{
    return [self initWithSVGData:data error:nil];
}

- (void)setParser:(IJSVGParser*)parser
{
    _rootNode = [parser rootNodeWithSize:CGSizeZero];
    _parser = nil;
}

- (id)initWithSVGData:(NSData*)data error:(NSError**)error
{
    if ((self = [super init]) != nil) {
        NSError* anError = nil;

        // setup the parser directly from data to avoid creating an intermediate SVG
        // string
        IJSVGParser* parser = [[IJSVGParser alloc] initWithSVGData:data fileURL:nil error:&anError];
        self.parser = parser;

        [self _setupBasicInfoFromGroup];
        [self _setupBasicsFromAnyInitializer];

        // something went wrong :(
        if (_rootNode == nil) {
            if (error != NULL) {
                *error = anError;
            }
            self = nil;
            return nil;
        }
    }
    return self;
}

- (id)initWithSVGString:(NSString*)string
{
    return [self initWithSVGString:string error:nil];
}

- (id)initWithSVGString:(NSString*)string error:(NSError**)error
{
    if ((self = [super init]) != nil) {
        // this is basically the same as init with URL just
        // bypasses the loading of a file
        NSError* anError = nil;

        // setup the parser
        IJSVGParser* parser = [[IJSVGParser alloc] initWithSVGString:string fileURL:nil error:&anError];
        self.parser = parser;

        [self _setupBasicInfoFromGroup];
        [self _setupBasicsFromAnyInitializer];

        // something went wrong :(
        if (_rootNode == nil) {
            if (error != NULL) {
                *error = anError;
            }
            self = nil;
            return nil;
        }
    }
    return self;
}

- (void)performBlock:(dispatch_block_t)block
{
    block();
}

- (void)_setupBasicInfoFromGroup
{
    _nodesOutsideViewBox = nil;
    _artworkRenderer = nil;
    CGSize resolvingSize = _rootNode.clientSize;
    IJSVGTextFontResolver* resolver = [[IJSVGTextFontResolver alloc] initWithRenderingOptions:_renderingOptions];
    _viewBox = [[resolver rectByResolvingFontLengths:_rootNode.viewBox node:_rootNode] computeValue:resolvingSize];
    _intrinsicSize = _rootNode.intrinsicSize;
}

- (CGSize)size
{
    IJSVGTextFontResolver* resolver = [[IJSVGTextFontResolver alloc] initWithRenderingOptions:_renderingOptions];
    return [resolver resolveSize:_intrinsicSize percentage:IJSVG_SIZE_DEFAULT_CLIENT node:_rootNode];
}

- (IJSVGUnitSize*)intrinsicUnitSize
{
    return _intrinsicSize.copy;
}

// Sets the rendering defaults shared by every initializer.
- (void)_setupBasicsFromAnyInitializer
{
    _renderingOptions = [[IJSVGRenderingOptions alloc] init];
    self.style = [[IJSVGStyle alloc] init];
    self.renderingBackingScaleHelper = ^CGFloat {
        return 1.f;
    };

    // tell the thread manager we exist
    [IJSVGThreadManager.currentManager adopt:self];
}

- (BOOL)hasDynamicSize
{
    IJSVGUnitSize* size = _intrinsicSize;
    return size.width.usesPercentage || size.height.usesPercentage;
}

- (IJSVGIntrinsicDimensions)intrinsicDimensions
{
    return self.rootNode.intrinsicDimensions;
}

- (void)setTitle:(NSString*)title
{
    _rootNode.title = title;
}

- (NSString*)title
{
    return _rootNode.title;
}

- (void)setDesc:(NSString*)description
{
    _rootNode.desc = description;
}

- (NSString*)desc
{
    return _rootNode.desc;
}

- (NSString*)identifier
{
    return _rootNode.identifier;
}

// Calculates uniform fitting around the original canvas center.
- (CGAffineTransform)artworkFittingTransformIncludingFilters:(BOOL)includingFilters
{
    CGRect viewport = self.viewBox;
    if (CGRectIsEmpty(viewport) || !isfinite(CGRectGetMinX(viewport)) || !isfinite(CGRectGetMinY(viewport)) || !isfinite(CGRectGetMaxX(viewport)) || !isfinite(CGRectGetMaxY(viewport))) {
        return CGAffineTransformIdentity;
    }
    CGRect bounds = includingFilters ? self.artworkExtent : self.artworkBounds;
    if (CGRectIsEmpty(bounds) || !isfinite(CGRectGetMinX(viewport)) || !isfinite(CGRectGetMinY(viewport)) || !isfinite(CGRectGetMaxX(viewport)) || !isfinite(CGRectGetMaxY(viewport)) || !isfinite(CGRectGetMinX(bounds)) || !isfinite(CGRectGetMinY(bounds)) || !isfinite(CGRectGetMaxX(bounds)) || !isfinite(CGRectGetMaxY(bounds)) || CGRectContainsRect(viewport, bounds)) {
        return CGAffineTransformIdentity;
    }
    CGFloat horizontal = MAX(CGRectGetMidX(viewport) - CGRectGetMinX(bounds), CGRectGetMaxX(bounds) - CGRectGetMidX(viewport));
    CGFloat vertical = MAX(CGRectGetMidY(viewport) - CGRectGetMinY(bounds), CGRectGetMaxY(bounds) - CGRectGetMidY(viewport));

    // Divide before multiplying to avoid overflow for very large coordinates.
    CGFloat scale = MIN(1.f, MIN((viewport.size.width / 2.f) / horizontal, (viewport.size.height / 2.f) / vertical));
    if (!isfinite(scale) || scale <= 0.f || scale >= 1.f - 1e-12) {
        return CGAffineTransformIdentity;
    }
    return CGAffineTransformMake(scale, 0.f, 0.f, scale, CGRectGetMidX(viewport) * (1.f - scale), CGRectGetMidY(viewport) * (1.f - scale));
}

// Replaces the fitting transform so repeated adjustments never accumulate
// scale.
- (void)fitArtworkToViewBox:(BOOL)enabled
{
    [self fitArtworkToViewBox:enabled includingFilters:NO];
}

// Fits the outer completed artwork so filter regions scale with their contents.
- (void)fitArtworkToViewBox:(BOOL)enabled includingFilters:(BOOL)includingFilters
{
    [self fitArtworkToViewBox:enabled includingFilters:includingFilters ignoringNodesOutsideViewBox:NO];
}

- (void)fitArtworkToViewBox:(BOOL)enabled ignoringNodesOutsideViewBox:(BOOL)ignoreOutside
{
    [self fitArtworkToViewBox:enabled includingFilters:NO ignoringNodesOutsideViewBox:ignoreOutside];
}

- (void)fitArtworkToViewBox:(BOOL)enabled includingFilters:(BOOL)includingFilters ignoringNodesOutsideViewBox:(BOOL)ignoreOutside
{
    BOOL needsReclassification = _artworkFittingHiddenNodes.count != 0 || _artworkFittingGroup.transforms.count != 0;

    // Undo our visibility changes before measuring the original artwork again.
    for (IJSVGNode* node in _artworkFittingHiddenNodes) {
        node.shouldRender = YES;
    }
    _artworkFittingHiddenNodes = nil;
    IJSVGRootNode* root = self.rootNode;
    if (root == nil) {
        return;
    }
    if (_artworkFittingRoot != root || (_artworkFittingGroup != nil && _artworkFittingGroup.parentNode != root)) {
        _artworkFittingRoot = nil;
        _artworkFittingGroup = nil;
    }
    _artworkFittingGroup.transforms = @[];
    if (needsReclassification) {
        _nodesOutsideViewBox = nil;
        _artworkRenderer = nil;
    }
    if (enabled && ignoreOutside) {
        // The first query classifies the entire tree, reuse it for this operation.
        [self isNodeOutsideViewBox:root];
        NSMutableSet<IJSVGNode*>* hidden = [NSMutableSet set];
        for (IJSVGNode* node in _nodesOutsideViewBox) {
            if (node.shouldRender) {
                [hidden addObject:node];
                node.shouldRender = NO;
            }
        }
        _artworkFittingHiddenNodes = hidden.copy;
        [_artworkRenderer hideNodesInMeasurements:_artworkFittingHiddenNodes];
    }
    if (enabled) {
        // The outside node pass already resolved and updated the measurement tree.
        if (!ignoreOutside) {
            _artworkRenderer = nil;
        }
        CGAffineTransform transform = [self artworkFittingTransformIncludingFilters:includingFilters];
        if (!CGAffineTransformIsIdentity(transform)) {
            if (_artworkFittingGroup == nil) {
                _artworkFittingGroup = [[IJSVGGroup alloc] init];
                [_artworkFittingGroup addChildren:root.children];
                [root addChild:_artworkFittingGroup];
                _artworkFittingRoot = root;
            }

            // Preserve full precision without formatting and parsing an SVG string.
            IJSVGTransform* fitting = [[IJSVGTransform alloc] init];
            fitting.command = IJSVGTransformCommandMatrix;
            CGFloat parameters[] = { transform.a, transform.b, transform.c, transform.d, transform.tx, transform.ty };
            [fitting setParameters:parameters count:6];
            _artworkFittingGroup.transforms = @[ fitting ];
        }
    }
    [self setNeedsDisplay];
}

// Share measurement state without disturbing the context dependent render tree.
- (IJSVGQuartzRenderer*)artworkRenderer
{
    if (_artworkRenderer == nil) {
        _artworkRenderer = [[IJSVGQuartzRenderer alloc] init];
        _artworkRenderer.style = _style;
        _artworkRenderer.renderingOptions = _renderingOptions ?: [[IJSVGRenderingOptions alloc] init];
    }
    return _artworkRenderer;
}

// Measures conservative effect coverage without clipping the outer viewport.
- (NSArray<IJSVGRegion*>*)regionsInRect:(CGRect)rect
{
    NSMutableArray<IJSVGRegion*>* links = [NSMutableArray array];
    for (IJSVGRegion* region in [self regionsInRect:rect coordinateSpace:IJSVGRegionCoordinateSpaceDestination nodeTypes:@[ @(IJSVGNodeTypeAnchor) ]]) {
        if (region.value != nil) {
            [links addObject:region];
        }
    }
    return links.copy;
}

- (NSArray<IJSVGRegion*>*)regionsForNode:(IJSVGNode*)node inRect:(CGRect)rect coordinateSpace:(IJSVGRegionCoordinateSpace)coordinateSpace
{
    return [self regionsInRect:rect coordinateSpace:coordinateSpace nodeTypes:nil matchingNode:node identifier:nil];
}

- (NSArray<IJSVGRegion*>*)regionsForIdentifier:(NSString*)identifier inRect:(CGRect)rect coordinateSpace:(IJSVGRegionCoordinateSpace)coordinateSpace
{
    return [self regionsInRect:rect coordinateSpace:coordinateSpace nodeTypes:nil matchingNode:nil identifier:identifier];
}

- (NSArray<IJSVGRegion*>*)regionsInRect:(CGRect)rect coordinateSpace:(IJSVGRegionCoordinateSpace)coordinateSpace nodeTypes:(NSArray<NSNumber*>*)nodeTypes
{
    return [self regionsInRect:rect coordinateSpace:coordinateSpace nodeTypes:nodeTypes matchingNode:nil identifier:nil];
}

- (NSArray<IJSVGRegion*>*)regionsInRect:(CGRect)rect coordinateSpace:(IJSVGRegionCoordinateSpace)coordinateSpace nodeTypes:(NSArray<NSNumber*>*)nodeTypes matchingNode:(IJSVGNode*)node identifier:(NSString*)identifier
{
    if (_rootNode == nil || CGRectIsEmpty(rect) || CGRectIsInfinite(rect) || !isfinite(rect.origin.x) || !isfinite(rect.origin.y) || !isfinite(rect.size.width) || !isfinite(rect.size.height)) {
        return @[];
    }
    if (_rootNode.containsRelativeUnits && !CGSizeEqualToSize(_rootNode.clientSize, rect.size)) {
        _rootNode.clientSize = rect.size;
        [self _setupBasicInfoFromGroup];
    }
    IJSVGQuartzRenderer* renderer = [[IJSVGQuartzRenderer alloc] init];
    renderer.style = _style;
    renderer.renderingOptions = _renderingOptions;
    return [renderer regionsForRootNode:_rootNode inRect:rect coordinateSpace:coordinateSpace nodeTypes:nodeTypes matchingNode:node identifier:identifier];
}

- (CGRect)artworkExtent
{
    IJSVGRootNode* root = self.rootNode;
    if (root == nil) {
        return CGRectNull;
    }
    return [self.artworkRenderer artworkBoundsForRootNode:root includingFilters:YES];
}

// Measures styled geometry without clipping it to the outer viewport.
- (CGRect)artworkBounds
{
    IJSVGRootNode* root = self.rootNode;
    if (root == nil) {
        return CGRectNull;
    }
    return [self.artworkRenderer artworkBoundsForRootNode:root includingFilters:NO];
}

- (CGPathRef)outlinePathIncludingFilterExtents:(BOOL)includingFilterExtents preservingHoles:(BOOL)preservingHoles
{
    return [self.artworkRenderer outlinePathForRootNode:self.rootNode includingFilterExtents:includingFilterExtents preservingHoles:preservingHoles];
}

- (BOOL)isNodeOutsideViewBox:(IJSVGNode* __unsafe_unretained)node
{
    // Borrow the argument for cached lookups, retain it only while resolving.
    if (_nodesOutsideViewBox != nil) {
        return [_nodesOutsideViewBox containsObject:node];
    }
    IJSVGNode* queryNode = node;
    IJSVGRootNode* root = self.rootNode;
    if (root == nil || queryNode == nil) {
        return NO;
    }
    if (_nodesOutsideViewBox == nil) {
        _nodesOutsideViewBox = [self.artworkRenderer nodesOutsideViewBox:self.viewBox ofRootNode:root];
    }
    return [_nodesOutsideViewBox containsObject:queryNode];
}

- (CGRect)viewBox
{
    return _viewBox;
}

- (IJSVGRootNode*)rootNode
{
    return _rootNode;
}

- (NSSet<IJSVG*>*)directDescendSVGs
{
    NSMutableSet<IJSVG*>* svgs = [[NSMutableSet alloc] init];
    NSArray<IJSVGNode*>* nodes = [self.rootNode childrenOfType:IJSVGNodeTypeSVG];
    for (IJSVGNode* node in nodes) {
        IJSVG* newSVG = nil;
        newSVG = [[self.class alloc] initWithRootNode:(IJSVGRootNode*)node];
        [svgs addObject:newSVG];
    }
    return svgs;
}

- (IJSVGExporter*)exporterWithSize:(CGSize)size options:(IJSVGExporterOptions)options floatingPointOptions:(IJSVGFloatingPointOptions)floatingPointOptions
{
    return [[IJSVGExporter alloc] initWithRootNode:_rootNode size:size style:_style renderingOptions:_renderingOptions options:options floatingPointOptions:floatingPointOptions];
}

- (NSString*)SVGStringWithOptions:(IJSVGExporterOptions)options
{
    IJSVGFloatingPointOptions fpo = IJSVGFloatingPointOptionsDefault();
    return [self exporterWithSize:_viewBox.size options:options floatingPointOptions:fpo].SVGString;
}

- (NSString*)SVGStringWithOptions:(IJSVGExporterOptions)options floatingPointOptions:(IJSVGFloatingPointOptions)floatingPointOptions
{
    return [self exporterWithSize:_viewBox.size options:options floatingPointOptions:floatingPointOptions].SVGString;
}

- (NSString*)SVGStringWithSize:(CGSize)size options:(IJSVGExporterOptions)options
{
    IJSVGFloatingPointOptions fpo = IJSVGFloatingPointOptionsDefault();
    return [self exporterWithSize:size options:options floatingPointOptions:fpo].SVGString;
}

- (NSString*)SVGStringWithSize:(CGSize)size options:(IJSVGExporterOptions)options floatingPointOptions:(IJSVGFloatingPointOptions)floatingPointOptions
{
    return [self exporterWithSize:size options:options floatingPointOptions:floatingPointOptions].SVGString;
}

- (CGImageRef)newCGImageRefWithSize:(CGSize)size flipped:(BOOL)flipped error:(NSError**)error
{
    return [self newCGImageRefWithSize:size flipped:flipped colorSpace:IJSVGColor.defaultColorSpace error:error];
}

// Preserves rendering without a cancellation token.
- (CGImageRef)newCGImageRefWithSize:(CGSize)size flipped:(BOOL)flipped colorSpace:(CGColorSpaceRef)colorSpace error:(NSError**)error
{
    return [self newCGImageRefWithSize:size flipped:flipped colorSpace:colorSpace cancellationToken:nil error:error];
}

// Keeps cancellation local to this synchronous render and discards partial caches.
- (CGImageRef)newCGImageRefWithSize:(CGSize)size flipped:(BOOL)flipped colorSpace:(CGColorSpaceRef)colorSpace cancellationToken:(IJSVGCancellationToken*)cancellationToken error:(NSError**)error
{
    // Keep the borrowed flag alive even if the caller releases its reference.
    IJSVGCancellationToken* token __attribute__((objc_precise_lifetime)) = cancellationToken;
    const atomic_bool* previous = IJSVGCurrentRenderCancellation;
    IJSVGCurrentRenderCancellation = [token cancellationFlag];
    @try {
        CGImageRef image = NULL;
        if (!IJSVGCancellationIsCancelled(IJSVGCurrentRenderCancellation)) {
            image = [self renderBitmapWithSize:size flipped:flipped colorSpace:colorSpace error:error];
        }
        if (IJSVGCancellationIsCancelled(IJSVGCurrentRenderCancellation)) {
            if (image != NULL) {
                CGImageRelease(image);
            }
            _quartzRenderer = nil;
            if (error != NULL) {
                *error = [NSError errorWithDomain:IJSVGErrorDomain code:IJSVGErrorCancelled userInfo:nil];
            }
            return NULL;
        }
        return image;
    } @finally {
        IJSVGCurrentRenderCancellation = previous;
    }
}

// Allocates and releases the bitmap around the synchronous drawing operation.
- (CGImageRef)renderBitmapWithSize:(CGSize)size flipped:(BOOL)flipped colorSpace:(CGColorSpaceRef)colorSpace error:(NSError**)error
{
    if (colorSpace == NULL || CGColorSpaceGetModel(colorSpace) != kCGColorSpaceModelRGB) {
        return IJSVGRasterImageFailure(error, @"Raster rendering requires an RGB color space.");
    }

    // setup the drawing rect, this is used for both the intial drawing
    // and the backing scale helper block
    CGRect rect = (CGRect) { .origin = CGPointZero, .size = (CGSize)size };

    // make sure we setup the scale based on the backing scale factor
    CGFloat scale = [self backingScaleFactor];

    // Preserve the existing truncation before applying the backing scale.
    if (!isfinite(size.width) || !isfinite(size.height) || !isfinite(scale)
        || size.width < 1 || size.height < 1 || size.width > INT_MAX || size.height > INT_MAX
        || scale <= 0 || (int)size.width * scale > INT_MAX || (int)size.height * scale > INT_MAX) {
        return IJSVGRasterImageFailure(error, @"Invalid raster image dimensions or backing scale.");
    }
    size_t width = (int)((int)size.width * scale);
    size_t height = (int)((int)size.height * scale);

    // use correct memory alignment for performance.
    size_t bytesPerRow = ((width * 4) + 15) & ~15;
    if (height > SIZE_MAX / bytesPerRow) {
        return IJSVGRasterImageFailure(error, @"Raster image allocation is too large.");
    }
    size_t bufferSize = height * bytesPerRow;

    void* data = valloc(bufferSize);
    if (data == NULL) {
        return IJSVGRasterImageFailure(error, @"Unable to allocate the raster image buffer.");
    }
    memset(data, 0, bufferSize);

    CGBitmapInfo info = kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Host;
    CGContextRef ref = CGBitmapContextCreate(data, width, height, 8, bytesPerRow, colorSpace, info);
    if (ref == NULL) {
        free(data);
        return IJSVGRasterImageFailure(error, @"Unable to create a bitmap context in the supplied color space.");
    }

    // scale the context
    CGContextScaleCTM(ref, scale, scale);

    if (flipped == YES) {
        CGContextTranslateCTM(ref, 0.f, size.height);
        CGContextScaleCTM(ref, 1.f, -1.f);
    }

    // draw the SVG into the context
    [self _drawInRect:rect context:ref error:error];

    // create the image from the context
    CGImageRef imageRef = IJSVGCancellationIsCancelled(IJSVGCurrentRenderCancellation) ? NULL : CGBitmapContextCreateImage(ref);

    // The caller owns colorSpace. The image retains what it needs.
    CGContextRelease(ref);
    free(data);
    if (imageRef == NULL) {
        return IJSVGRasterImageFailure(error, @"Unable to create the raster image.");
    }
    return imageRef;
}

- (CGSize)sizeByMaintainingAspectRatioWithSize:(CGSize)aSize
{
    IJSVGTextFontResolver* resolver = [[IJSVGTextFontResolver alloc] initWithRenderingOptions:_renderingOptions];
    CGSize ogSize = [resolver resolveSize:_rootNode.intrinsicSize percentage:aSize node:_rootNode];
    CGFloat ratio = 0.f;
    CGFloat imageWidth = ogSize.width;
    CGFloat imageHeight = ogSize.height;
    CGFloat maxWidth = aSize.width;
    CGFloat maxHeight = aSize.height;
    if (imageWidth > imageHeight) {
        ratio = maxWidth / imageWidth;
    } else {
        ratio = maxHeight / imageHeight;
    }
    ogSize.width = ceilf(imageWidth * ratio);
    ogSize.height = ceilf(imageHeight * ratio);
    return ogSize;
}

- (NSData*)PDFData
{
    return [self PDFData:nil];
}

- (NSData*)PDFData:(NSError**)error
{
    return [self PDFDataWithRect:(CGRect) { .origin = CGPointZero, .size = _viewBox.size } error:error];
}

- (NSData*)PDFDataWithRect:(CGRect)rect
{
    return [self PDFDataWithRect:rect error:nil];
}

- (NSData*)PDFDataWithRect:(CGRect)rect error:(NSError**)error
{
    // create the data for the PDF
    NSMutableData* data = [[NSMutableData alloc] init];

    // assign the data to the consumer
    CGDataConsumerRef dataConsumer = CGDataConsumerCreateWithCFData((CFMutableDataRef)data);
    const CGRect box = CGRectMake(rect.origin.x, rect.origin.y, rect.size.width, rect.size.height);

    // create the context
    CGContextRef context = CGPDFContextCreate(dataConsumer, &box, NULL);

    CGContextBeginPage(context, &box);

    // the context is currently upside down, doh! flip it...
    CGContextScaleCTM(context, 1, -1);
    CGContextTranslateCTM(context, 0, -box.size.height);

    // make sure we set the masks to path bits n bobs
    // draw the icon
    [self _drawInRect:(CGRect)box context:context error:error];

    CGContextEndPage(context);

    // clean up
    CGPDFContextClose(context);
    CGContextRelease(context);
    CGDataConsumerRelease(dataConsumer);
    return data;
}

- (void)drawInRect:(CGRect)rect context:(CGContextRef)context
{
    [self _drawInRect:rect context:context error:nil];
}

- (BOOL)drawInRect:(CGRect)rect context:(CGContextRef)context error:(NSError**)error
{
    return [self _drawInRect:rect context:context error:error];
}

// Draws using the current rendering quality and sizing options.
// Discards cancelled drawing caches, including those of embedded SVG images.
- (BOOL)_drawInRect:(CGRect)rect context:(CGContextRef)ctx error:(NSError**)error
{
    if (ctx == NULL) {
        return NO;
    }
    CGContextSaveGState(ctx);
    @try {
        CGFloat backingScale = MAX([self backingScaleFactor], 1.f);
        CGInterpolationQuality quality;
        switch (_renderingOptions.renderQuality) {
            case kIJSVGRenderQualityLow: {
                quality = kCGInterpolationLow;
                break;
            }
            case kIJSVGRenderQualityOptimized: {
                quality = kCGInterpolationMedium;
                break;
            }
            default: {
                quality = kCGInterpolationHigh;
            }
        }
        CGContextSetInterpolationQuality(ctx, quality);
        if (_rootNode.containsRelativeUnits && !CGSizeEqualToSize(_rootNode.clientSize, rect.size)) {
            _rootNode.clientSize = rect.size;
            [self _setupBasicInfoFromGroup];
        }
        if (_quartzRenderer == nil) {
            _quartzRenderer = [[IJSVGQuartzRenderer alloc] init];
            _quartzRenderer.style = _style;
            _quartzRenderer.renderingOptions = _renderingOptions;
        }
        [_quartzRenderer renderNode:_rootNode inContext:ctx viewPort:rect backingScale:backingScale];
        if (IJSVGCancellationIsCancelled(IJSVGCurrentRenderCancellation)) {
            _quartzRenderer = nil;
            if (error != NULL) {
                *error = [NSError errorWithDomain:IJSVGErrorDomain code:IJSVGErrorCancelled userInfo:nil];
            }
            return NO;
        }
    } @finally {
        CGContextRestoreGState(ctx);
    }
    return YES;
}

// Returns a snapshot that can be edited without changing active rendering.
- (IJSVGRenderingOptions*)renderingOptions
{
    return _renderingOptions.copy;
}

// Captures options and rebuilds the resolved Quartz paints.
- (void)setRenderingOptions:(IJSVGRenderingOptions*)renderingOptions
{
    _renderingOptions = renderingOptions.copy ?: [[IJSVGRenderingOptions alloc] init];
    [self _setupBasicInfoFromGroup];
    _quartzRenderer = nil;
    _nodesOutsideViewBox = nil;
    _artworkRenderer = nil;
}

- (void)setStyle:(IJSVGStyle*)style
{
    _style = style;
    [self setNeedsDisplay];
}

- (CGFloat)backingScaleFactor
{
    __block CGFloat scale = 1.f;
    if (self.renderingBackingScaleHelper != nil) {
        scale = (self.renderingBackingScaleHelper)();
    }
    scale = MAX(1.f, scale);
    return _backingScale = scale;
}

- (void)setNeedsDisplay
{
    [self invalidatePaints];
}

- (void)invalidatePaints
{
    __weak IJSVG* weakSelf = self;
    [self performBlock:^{
        IJSVG* strongSelf = weakSelf;
        strongSelf->_quartzRenderer = nil;
        strongSelf->_nodesOutsideViewBox = nil;
        strongSelf->_artworkRenderer = nil;
    }];
}

- (IJSVGTraitedColorStorage*)colors
{
    return [_rootNode colorsWithStyle:_style];
}

#pragma mark matching

- (BOOL)containsNodesMatchingTraits:(IJSVGNodeTraits)traits
{
    return [_rootNode containsNodesMatchingTraits:traits];
}

@end
