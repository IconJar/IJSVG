//
//  IJSVGParser.m
//  IJSVG
//
//  Created by Curtis Hard on 30/08/2014.
//  Copyright (c) 2014 Curtis Hard. All rights reserved.
//

#import <IJSVG/IJSVG.h>
#import <IJSVG/IJSVGFilterPrimitive.h>
#import <IJSVG/IJSVGMarker.h>
#import <IJSVG/IJSVGParser.h>
#import <IJSVG/IJSVGParsing.h>
#import <IJSVG/IJSVGText.h>
#import <IJSVG/IJSVGThreadManager.h>
#import <IJSVG/IJSVGUnitPoint.h>
#import <IJSVG/IJSVGUnitRect.h>
#import <IJSVGByteCache.h>
#import <IJSVGByteHash.h>
#import <IJSVGCSSMathExpression.h>
#import <IJSVGCSSParser.h>
#import <IJSVGCSSVariables.h>
#import <IJSVGCancellation.h>
#import <IJSVGGradientGeometry.h>
#import <IJSVGGradientStops.h>
#import <IJSVGInheritedElement.h>
#import <IJSVGNodeParsing.h>
#import <IJSVGParsedPathCache.h>
#import <IJSVGParserTextUtils.h>
#import <IJSVGParserUtils.h>
#import <IJSVGStyleSheetUtils.h>
#import <IJSVGSwitch.h>
#import <IJSVGXML.h>

static IJSVGFilter* IJSVGCSSColorFilter(const IJSVGCSSComponents* components, NSUInteger index)
{
    const IJSVGCSSComponent* function = components->values + index;
    if (function->kind != IJSVGCSSComponentFunction || function->function < IJSVGCSSFunctionBrightness || function->function > IJSVGCSSFunctionSepia) {
        return nil;
    }
    BOOL angle = function->function == IJSVGCSSFunctionHueRotate;
    CGFloat amount = angle ? 0 : 1;
    if (index + 1 < function->next) {
        const IJSVGCSSComponent* argument = components->values + index + 1;
        if (argument->next != function->next) {
            return nil;
        }
        if (angle) {
            amount = argument->number;
            if (argument->kind == IJSVGCSSComponentNumber && amount == 0) {
                amount = 0;
            } else if (argument->kind == IJSVGCSSComponentDimension && argument->angleUnit != IJSVGCSSAngleUnitNone) {
                switch (argument->angleUnit) {
                    case IJSVGCSSAngleUnitRadians:
                        amount *= 180 / M_PI;
                        break;
                    case IJSVGCSSAngleUnitGradians:
                        amount *= .9;
                        break;
                    case IJSVGCSSAngleUnitTurns:
                        amount *= 360;
                        break;
                    default:
                        break;
                }
            } else if (!IJSVGCSSMathExpressionEvaluateAngle(components, index + 1, &amount)) {
                return nil;
            }
        } else {
            if (argument->kind == IJSVGCSSComponentNumber || argument->kind == IJSVGCSSComponentPercentage) {
                amount = argument->number * (argument->kind == IJSVGCSSComponentPercentage ? .01 : 1);
            } else {
                IJSVGCSSNumericValue number;
                if (!IJSVGCSSMathExpressionEvaluateNumber(components, index + 1, 1, &number)) {
                    return nil;
                }
                amount = number.value;
            }
            if (amount < 0) {
                if (!IJSVGCSSFunctionIsCalculation(argument->function)) {
                    return nil;
                }
                amount = 0;
            }
        }
    }
    if (!isfinite(amount)) {
        return nil;
    }
    IJSVGFilter* filter = [[IJSVGFilter alloc] init];
    IJSVGMarkBuiltInNode(filter, IJSVGNodeTypeFilter);
    filter.usesSourceRegion = YES;
    filter.filterColorInterpolation = IJSVGColorInterpolationSRGB;
    IJSVGFilterPrimitive* primitive = [[IJSVGNodeClassForType(IJSVGNodeTypeFilterColorMatrix) alloc] init];
    primitive.filterColorInterpolation = IJSVGColorInterpolationSRGB;
    if (angle || function->function == IJSVGCSSFunctionSaturate) {
        primitive.parameters = @{IJSVGAttributeType : angle ? @"hueRotate" : @"saturate",
            IJSVGAttributeValues : @(amount).stringValue};
    } else {
        CGFloat matrix[20] = { 1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0 };
        switch (function->function) {
            case IJSVGCSSFunctionBrightness:
                matrix[0] = matrix[6] = matrix[12] = amount;
                break;
            case IJSVGCSSFunctionContrast:
                matrix[0] = matrix[6] = matrix[12] = amount;
                matrix[4] = matrix[9] = matrix[14] = .5 * (1 - amount);
                break;
            case IJSVGCSSFunctionInvert:
                amount = MIN(amount, 1);
                matrix[0] = matrix[6] = matrix[12] = 1 - 2 * amount;
                matrix[4] = matrix[9] = matrix[14] = amount;
                break;
            case IJSVGCSSFunctionOpacity:
                matrix[18] = MIN(amount, 1);
                break;
            case IJSVGCSSFunctionGrayscale: {
                amount = MIN(amount, 1);
                const CGFloat luminance[3] = { .2126, .7152, .0722 };
                for (NSUInteger row = 0; row < 3; row++) {
                    for (NSUInteger column = 0; column < 3; column++) {
                        matrix[row * 5 + column] = (row == column ? 1 - amount : 0) + amount * luminance[column];
                    }
                }
                break;
            }
            case IJSVGCSSFunctionSepia: {
                amount = MIN(amount, 1);
                const CGFloat sepia[9] = { .393, .769, .189, .349, .686, .168, .272, .534, .131 };
                for (NSUInteger row = 0; row < 3; row++) {
                    for (NSUInteger column = 0; column < 3; column++) {
                        matrix[row * 5 + column] = (row == column ? 1 - amount : 0) + amount * sepia[row * 3 + column];
                    }
                }
                break;
            }
            default:
                return nil;
        }
        NSMutableArray<NSString*>* values = [[NSMutableArray alloc] initWithCapacity:20];
        for (NSUInteger component = 0; component < 20; component++) {
            [values addObject:@(matrix[component]).stringValue];
        }
        primitive.parameters = @ { IJSVGAttributeType : @"matrix", IJSVGAttributeValues : [values componentsJoinedByString:@" "] };
    }
    [filter addChild:primitive];
    return filter;
}

static IJSVGUnitLength* IJSVGCSSFilterLength(const IJSVGCSSComponents* components, NSUInteger index, BOOL nonnegative)
{
    const IJSVGCSSComponent* token = components->values + index;
    if (IJSVGCSSFunctionIsCalculation(token->function)) {
        IJSVGCSSMathExpression* expression = [IJSVGCSSMathExpression expressionWithComponents:components atIndex:index];
        if (expression == nil || expression.lengthExponent != 1 || expression.usesPercentage) {
            return nil;
        }
        return [IJSVGUnitLength unitWithCalculationExpression:expression allowNegative:!nonnegative];
    }
    if (!isfinite(token->number) || (nonnegative && token->negativeNonzero)) {
        return nil;
    }
    if (token->kind == IJSVGCSSComponentNumber && token->number == 0) {
        return IJSVGZeroUnitLength;
    }
    if (token->kind != IJSVGCSSComponentDimension || token->unit < IJSVGUnitLengthTypeCM || token->unit > IJSVGUnitLengthTypeEX) {
        return nil;
    }
    return [IJSVGUnitLength unitWithFloat:IJSVGConvertUnitValue(token->number, token->unit)
                                     type:(token->unit == IJSVGUnitLengthTypeEM || token->unit == IJSVGUnitLengthTypeEX) ? token->unit : IJSVGUnitLengthTypeNumber
                             originalType:token->unit
                                  inherit:NO];
}

static IJSVGFilter* IJSVGCSSSpatialFilter(const IJSVGCSSComponents* components, NSUInteger index)
{
    const IJSVGCSSComponent* function = components->values + index;
    if (function->kind != IJSVGCSSComponentFunction || (function->function != IJSVGCSSFunctionBlur && function->function != IJSVGCSSFunctionDropShadow)) {
        return nil;
    }
    BOOL shadow = function->function == IJSVGCSSFunctionDropShadow;
    IJSVGUnitLength* lengths[3] = { nil, nil, nil };
    NSUInteger count = 0;
    NSString* color = nil;
    BOOL endedLengths = NO;
    for (NSUInteger child = index + 1; child < function->next; child = components->values[child].next) {
        const IJSVGCSSComponent* token = components->values + child;
        if (child != index + 1 && !token->precedingWhitespace) {
            return nil;
        }
        IJSVGUnitLength* length = IJSVGCSSFilterLength(components, child, !shadow || count == 2);
        if (length != nil) {
            if (endedLengths || count >= (shadow ? 3 : 1)) {
                return nil;
            }
            lengths[count++] = length;
        } else {
            if (!shadow || color != nil || (count != 0 && count < 2)) {
                return nil;
            }
            NSUInteger colorLength = token->length;
            if (token->kind == IJSVGCSSComponentDelimiter && token->symbol == '#') {
                NSUInteger next = token->next;
                if (next >= function->next || components->values[next].offset != token->offset + token->length) {
                    return nil;
                }
                colorLength += components->values[next].length;
                uint32_t rgba;
                if (!IJSVGParseHexColorBytes(components->bytes + token->offset, colorLength, &rgba)) {
                    return nil;
                }
                child = next;
            }
            if (token->kind == IJSVGCSSComponentFunction) {
                NSUInteger channels = 0;
                for (NSUInteger argument = child + 1; argument < token->next; argument = components->values[argument].next) {
                    channels += components->values[argument].kind != IJSVGCSSComponentDelimiter;
                }
                if (channels < 3) {
                    return nil;
                }
            }
            color = [[NSString alloc] initWithBytes:components->bytes + token->offset length:colorLength encoding:NSUTF8StringEncoding];
            BOOL current = [color caseInsensitiveCompare:IJSVGColorCurrentColorName] == NSOrderedSame;
            BOOL transparent = [color caseInsensitiveCompare:@"transparent"] == NSOrderedSame;
            if (!current && !transparent && [IJSVGColor colorFromString:color] == NULL) {
                return nil;
            }
            endedLengths = count != 0;
        }
    }
    if (shadow && count < 2) {
        return nil;
    }
    IJSVGFilter* filter = [[IJSVGFilter alloc] init];
    IJSVGMarkBuiltInNode(filter, IJSVGNodeTypeFilter);
    filter.usesSourceRegion = YES;
    filter.filterColorInterpolation = IJSVGColorInterpolationSRGB;
    filter.cssBlurRadius = lengths[shadow ? 2 : 0] ?: IJSVGZeroUnitLength;
    filter.cssShadowX = shadow ? lengths[0] : nil;
    filter.cssShadowY = shadow ? lengths[1] : nil;
    IJSVGFilterPrimitive* primitive = [[IJSVGNodeClassForType(shadow ? IJSVGNodeTypeFilterDropShadow : IJSVGNodeTypeFilterGaussianBlur) alloc] init];
    primitive.filterColorInterpolation = IJSVGColorInterpolationSRGB;
    primitive.parameters = shadow ? @ { IJSVGAttributeFloodColor : color ?: IJSVGColorCurrentColorName } : @ {};
    [filter addChild:primitive];
    return filter;
}

// Hash every character to reduce table probes for patterned SVG IDs.
// Short identifiers avoid UTF8 conversion and its temporary string storage.
// Called for every table probe, so short identifiers use the CoreFoundation
// accessors directly instead of sending messages to the string.
static CFHashCode IJSVGParserIdentifierHash(const void* value)
{
    CFStringRef reference = (CFStringRef)value;
    CFIndex length = CFStringGetLength(reference);
    if (length <= 64) {
        unichar characters[64];
        CFStringGetCharacters(reference, CFRangeMake(0, length), characters);
        return (CFHashCode)IJSVGHashBytes(characters, (size_t)length * sizeof(unichar));
    }
    NSString* string = (__bridge NSString*)value;
    const char* bytes = string.UTF8String;
    return bytes != NULL ? (CFHashCode)IJSVGHashBytes(bytes, [string lengthOfBytesUsingEncoding:NSUTF8StringEncoding]) : CFHash(value);
}

// Newly created nodes derive canonical names from their type. Only unknown
// elements and noncanonical source spelling need an explicit name override.
// Canonical names are constant strings, so their bytes are usually available
// without a converted copy.
static void IJSVGPreserveElementName(IJSVGNode* node, IJSVGXMLNode* element)
{
    NSString* name = node.name;
    const char* canonical = name == nil ? NULL : CFStringGetCStringPtr((__bridge CFStringRef)name, kCFStringEncodingUTF8);
    if (canonical == NULL) {
        canonical = name.UTF8String;
    }
    if (canonical == NULL || strcmp(canonical, element->name) != 0) {
        node.name = IJSVGXMLLocalName(element);
    }
}

NSString* const IJSVGStringObjectBoundingBox = @"objectBoundingBox";
NSString* const IJSVGStringUserSpaceOnUse = @"userSpaceOnUse";
NSString* const IJSVGStringNone = @"none";
NSString* const IJSVGStringRound = @"round";
NSString* const IJSVGStringSquare = @"square";
NSString* const IJSVGStringBevel = @"bevel";
NSString* const IJSVGStringButt = @"butt";
NSString* const IJSVGStringMiter = @"miter";
NSString* const IJSVGStringInherit = @"inherit";
NSString* const IJSVGStringEvenOdd = @"evenodd";
NSString* const IJSVGStringAuto = @"auto";
NSString* const IJSVGStringStrokeWidth = @"strokeWidth";
NSString* const IJSVGStringNonScalingStroke = @"non-scaling-stroke";
NSString* const IJSVGStringDegrees = @"deg";
NSString* const IJSVGStringRadians = @"rad";
NSString* const IJSVGStringGradians = @"grad";
NSString* const IJSVGStringAutoStartReverse = @"auto-start-reverse";
NSString* const IJSVGStringContextFill = @"context-fill";
NSString* const IJSVGStringContextStroke = @"context-stroke";

// SVG filter attribute values and predefined inputs.
NSString* const IJSVGStringNormal = @"normal";
NSString* const IJSVGStringMultiply = @"multiply";
NSString* const IJSVGStringScreen = @"screen";
NSString* const IJSVGStringDarken = @"darken";
NSString* const IJSVGStringLighten = @"lighten";
NSString* const IJSVGStringOverlay = @"overlay";
NSString* const IJSVGStringColorDodge = @"color-dodge";
NSString* const IJSVGStringColorBurn = @"color-burn";
NSString* const IJSVGStringHardLight = @"hard-light";
NSString* const IJSVGStringSoftLight = @"soft-light";
NSString* const IJSVGStringDifference = @"difference";
NSString* const IJSVGStringExclusion = @"exclusion";
NSString* const IJSVGStringHue = @"hue";
NSString* const IJSVGStringSaturation = @"saturation";
NSString* const IJSVGStringColor = @"color";
NSString* const IJSVGStringLuminosity = @"luminosity";
NSString* const IJSVGStringMatrix = @"matrix";
NSString* const IJSVGStringSaturate = @"saturate";
NSString* const IJSVGStringHueRotate = @"hueRotate";
NSString* const IJSVGStringLuminanceToAlpha = @"luminanceToAlpha";
NSString* const IJSVGStringDilate = @"dilate";
NSString* const IJSVGStringOver = @"over";
NSString* const IJSVGStringIn = @"in";
NSString* const IJSVGStringOut = @"out";
NSString* const IJSVGStringAtop = @"atop";
NSString* const IJSVGStringLighter = @"lighter";
NSString* const IJSVGStringXor = @"xor";
NSString* const IJSVGStringArithmetic = @"arithmetic";
NSString* const IJSVGStringIdentity = @"identity";
NSString* const IJSVGStringTable = @"table";
NSString* const IJSVGStringDiscrete = @"discrete";
NSString* const IJSVGStringLinear = @"linear";
NSString* const IJSVGStringGamma = @"gamma";
NSString* const IJSVGStringTrue = @"true";
NSString* const IJSVGStringDuplicate = @"duplicate";
NSString* const IJSVGStringWrap = @"wrap";
NSString* const IJSVGStringFractalNoise = @"fractalNoise";
NSString* const IJSVGStringStitch = @"stitch";
NSString* const IJSVGStringBlack = @"black";
NSString* const IJSVGStringWhite = @"white";
NSString* const IJSVGStringSRGB = @"sRGB";
NSString* const IJSVGStringLinearRGB = @"linearRGB";
NSString* const IJSVGStringSourceGraphic = @"SourceGraphic";
NSString* const IJSVGStringSourceAlpha = @"SourceAlpha";
NSString* const IJSVGStringBackgroundImage = @"BackgroundImage";
NSString* const IJSVGStringBackgroundAlpha = @"BackgroundAlpha";
NSString* const IJSVGStringFillPaint = @"FillPaint";
NSString* const IJSVGStringStrokePaint = @"StrokePaint";
NSString* const IJSVGStringChannelR = @"R";
NSString* const IJSVGStringChannelG = @"G";
NSString* const IJSVGStringChannelB = @"B";
NSString* const IJSVGStringChannelA = @"A";

NSString* const IJSVGAttributeVersion = @"version";
NSString* const IJSVGAttributeXMLNS = @"xmlns";
NSString* const IJSVGAttributeXMLNSXlink = @"xmlns:xlink";
NSString* const IJSVGAttributeViewBox = @"viewBox";
NSString* const IJSVGAttributePreserveAspectRatio = @"preserveAspectRatio";
NSString* const IJSVGAttributeID = @"id";
NSString* const IJSVGAttributeClass = @"class";
NSString* const IJSVGAttributeX = @"x";
NSString* const IJSVGAttributeY = @"y";
NSString* const IJSVGAttributeWidth = @"width";
NSString* const IJSVGAttributeHeight = @"height";
NSString* const IJSVGAttributeOpacity = @"opacity";
NSString* const IJSVGAttributeStrokeOpacity = @"stroke-opacity";
NSString* const IJSVGAttributeStrokeWidth = @"stroke-width";
NSString* const IJSVGAttributeStrokeDashOffset = @"stroke-dashoffset";
NSString* const IJSVGAttributeFillOpacity = @"fill-opacity";
NSString* const IJSVGAttributeClipPath = @"clip-path";
NSString* const IJSVGAttributeClipPathUnits = @"clipPathUnits";
NSString* const IJSVGAttributeClipRule = @"clip-rule";
NSString* const IJSVGAttributeMask = @"mask";
NSString* const IJSVGAttributeGradientUnits = @"gradientUnits";
NSString* const IJSVGAttributeSpreadMethod = @"spreadMethod";
NSString* const IJSVGAttributePatternUnits = @"patternUnits";
NSString* const IJSVGAttributePatternContentUnits = @"patternContentUnits";
NSString* const IJSVGAttributePatternTransform = @"patternTransform";
NSString* const IJSVGAttributeMaskType = @"mask-type";
NSString* const IJSVGAttributeMaskUnits = @"maskUnits";
NSString* const IJSVGAttributeMaskContentUnits = @"maskContentUnits";
NSString* const IJSVGAttributeTransform = @"transform";
NSString* const IJSVGAttributeTransformOrigin = @"transform-origin";
NSString* const IJSVGAttributeTransformBox = @"transform-box";
NSString* const IJSVGAttributeRequiredExtensions = @"requiredExtensions";
NSString* const IJSVGAttributeSystemLanguage = @"systemLanguage";
NSString* const IJSVGAttributeGradientTransform = @"gradientTransform";
NSString* const IJSVGAttributeUnicode = @"unicode";
NSString* const IJSVGAttributeStrokeLineCap = @"stroke-linecap";
NSString* const IJSVGAttributeStrokeLineJoin = @"stroke-linejoin";
NSString* const IJSVGAttributeStroke = @"stroke";
NSString* const IJSVGAttributeStrokeDashArray = @"stroke-dasharray";
NSString* const IJSVGAttributeStrokeMiterLimit = @"stroke-miterlimit";
NSString* const IJSVGAttributeFill = @"fill";
NSString* const IJSVGAttributeFillRule = @"fill-rule";
NSString* const IJSVGAttributeBlendMode = @"mix-blend-mode";
NSString* const IJSVGAttributeIsolation = @"isolation";
NSString* const IJSVGAttributePaintOrder = @"paint-order";
NSString* const IJSVGAttributeVectorEffect = @"vector-effect";
NSString* const IJSVGAttributeColor = @"color";
NSString* const IJSVGAttributeVisibility = @"visibility";
NSString* const IJSVGAttributeDisplay = @"display";
NSString* const IJSVGAttributeStyle = @"style";
NSString* const IJSVGAttributeD = @"d";
NSString* const IJSVGAttributeXLink = @"xlink:href";
NSString* const IJSVGAttributeX1 = @"x1";
NSString* const IJSVGAttributeX2 = @"x2";
NSString* const IJSVGAttributeY1 = @"y1";
NSString* const IJSVGAttributeY2 = @"y2";
NSString* const IJSVGAttributeRX = @"rx";
NSString* const IJSVGAttributeRY = @"ry";
NSString* const IJSVGAttributeCX = @"cx";
NSString* const IJSVGAttributeCY = @"cy";
NSString* const IJSVGAttributeR = @"r";
NSString* const IJSVGAttributeFX = @"fx";
NSString* const IJSVGAttributeFY = @"fy";
NSString* const IJSVGAttributeFR = @"fr";
NSString* const IJSVGAttributePoints = @"points";
NSString* const IJSVGAttributeOffset = @"offset";
NSString* const IJSVGAttributeStopColor = @"stop-color";
NSString* const IJSVGAttributeStopOpacity = @"stop-opacity";
NSString* const IJSVGAttributeHref = @"href";
NSString* const IJSVGAttributeOverflow = @"overflow";
NSString* const IJSVGAttributeMarker = @"marker";
NSString* const IJSVGAttributeMarkerStart = @"marker-start";
NSString* const IJSVGAttributeMarkerMid = @"marker-mid";
NSString* const IJSVGAttributeMarkerEnd = @"marker-end";
NSString* const IJSVGAttributeRefX = @"refX";
NSString* const IJSVGAttributeRefY = @"refY";
NSString* const IJSVGAttributeMarkerWidth = @"markerWidth";
NSString* const IJSVGAttributeMarkerHeight = @"markerHeight";
NSString* const IJSVGAttributeMarkerUnits = @"markerUnits";
NSString* const IJSVGAttributeOrient = @"orient";
NSString* const IJSVGAttributeFilter = @"filter";
NSString* const IJSVGAttributeFilterUnits = @"filterUnits";
NSString* const IJSVGAttributePrimitiveUnits = @"primitiveUnits";

NSString* const IJSVGAttributeDX = @"dx";
NSString* const IJSVGAttributeDY = @"dy";
NSString* const IJSVGAttributeStdDeviation = @"stdDeviation";
NSString* const IJSVGAttributeFloodColor = @"flood-color";
NSString* const IJSVGAttributeFloodOpacity = @"flood-opacity";
NSString* const IJSVGAttributeIn = @"in";
NSString* const IJSVGAttributeResult = @"result";
NSString* const IJSVGAttributeIn2 = @"in2";
NSString* const IJSVGAttributeMode = @"mode";
NSString* const IJSVGAttributeType = @"type";
NSString* const IJSVGAttributeValues = @"values";
NSString* const IJSVGAttributeOperator = @"operator";
NSString* const IJSVGAttributeK1 = @"k1";
NSString* const IJSVGAttributeK2 = @"k2";
NSString* const IJSVGAttributeK3 = @"k3";
NSString* const IJSVGAttributeK4 = @"k4";
NSString* const IJSVGAttributeOrder = @"order";
NSString* const IJSVGAttributeKernelMatrix = @"kernelMatrix";
NSString* const IJSVGAttributeDivisor = @"divisor";
NSString* const IJSVGAttributeBias = @"bias";
NSString* const IJSVGAttributeTargetX = @"targetX";
NSString* const IJSVGAttributeTargetY = @"targetY";
NSString* const IJSVGAttributeEdgeMode = @"edgeMode";
NSString* const IJSVGAttributeKernelUnitLength = @"kernelUnitLength";
NSString* const IJSVGAttributePreserveAlpha = @"preserveAlpha";
NSString* const IJSVGAttributeSurfaceScale = @"surfaceScale";
NSString* const IJSVGAttributeDiffuseConstant = @"diffuseConstant";
NSString* const IJSVGAttributeSpecularConstant = @"specularConstant";
NSString* const IJSVGAttributeSpecularExponent = @"specularExponent";
NSString* const IJSVGAttributeLightingColor = @"lighting-color";
NSString* const IJSVGAttributeScale = @"scale";
NSString* const IJSVGAttributeXChannelSelector = @"xChannelSelector";
NSString* const IJSVGAttributeYChannelSelector = @"yChannelSelector";
NSString* const IJSVGAttributeRadius = @"radius";
NSString* const IJSVGAttributeBaseFrequency = @"baseFrequency";
NSString* const IJSVGAttributeNumOctaves = @"numOctaves";
NSString* const IJSVGAttributeSeed = @"seed";
NSString* const IJSVGAttributeStitchTiles = @"stitchTiles";
NSString* const IJSVGAttributeTableValues = @"tableValues";
NSString* const IJSVGAttributeSlope = @"slope";
NSString* const IJSVGAttributeIntercept = @"intercept";
NSString* const IJSVGAttributeAmplitude = @"amplitude";
NSString* const IJSVGAttributeExponent = @"exponent";
NSString* const IJSVGAttributeAzimuth = @"azimuth";
NSString* const IJSVGAttributeElevation = @"elevation";
NSString* const IJSVGAttributeZ = @"z";
NSString* const IJSVGAttributePointsAtX = @"pointsAtX";
NSString* const IJSVGAttributePointsAtY = @"pointsAtY";
NSString* const IJSVGAttributePointsAtZ = @"pointsAtZ";
NSString* const IJSVGAttributeLimitingConeAngle = @"limitingConeAngle";
NSString* const IJSVGAttributeColorInterpolationFilters = @"color-interpolation-filters";
NSString* const IJSVGAttributeImageRendering = @"image-rendering";
NSString* const IJSVGAttributeShapeRendering = @"shape-rendering";
NSString* const IJSVGAttributeColorInterpolation = @"color-interpolation";
NSString* const IJSVGAttributeEnableBackground = @"enable-background";
NSString* const IJSVGAttributeBackgroundColor = @"background-color";
NSString* const IJSVGAttributeMedia = @"media";

// SVG text presentation and positioning attributes.
NSString* const IJSVGAttributeFont = @"font";
NSString* const IJSVGAttributeFontFamily = @"font-family";
NSString* const IJSVGAttributeFontSize = @"font-size";
NSString* const IJSVGAttributeFontSizeAdjust = @"font-size-adjust";
NSString* const IJSVGAttributeFontWeight = @"font-weight";
NSString* const IJSVGAttributeFontStyle = @"font-style";
NSString* const IJSVGAttributeFontStretch = @"font-stretch";
NSString* const IJSVGAttributeFontVariant = @"font-variant";
NSString* const IJSVGAttributeFontVariantLigatures = @"font-variant-ligatures";
NSString* const IJSVGAttributeFontFeatureSettings = @"font-feature-settings";
NSString* const IJSVGAttributeFontKerning = @"font-kerning";
NSString* const IJSVGAttributeLetterSpacing = @"letter-spacing";
NSString* const IJSVGAttributeWordSpacing = @"word-spacing";
NSString* const IJSVGAttributeTextAnchor = @"text-anchor";
NSString* const IJSVGAttributeDirection = @"direction";
NSString* const IJSVGAttributeUnicodeBidi = @"unicode-bidi";
NSString* const IJSVGAttributeWritingMode = @"writing-mode";
NSString* const IJSVGAttributeTextOrientation = @"text-orientation";
NSString* const IJSVGAttributeDominantBaseline = @"dominant-baseline";
NSString* const IJSVGAttributeAlignmentBaseline = @"alignment-baseline";
NSString* const IJSVGAttributeBaselineShift = @"baseline-shift";
NSString* const IJSVGAttributeTextDecoration = @"text-decoration";
NSString* const IJSVGAttributeTextDecorationLine = @"text-decoration-line";
NSString* const IJSVGAttributeWhiteSpace = @"white-space";
NSString* const IJSVGAttributeLineHeight = @"line-height";
NSString* const IJSVGAttributeInlineSize = @"inline-size";
NSString* const IJSVGAttributeTextTransform = @"text-transform";
NSString* const IJSVGAttributeTextOverflow = @"text-overflow";
NSString* const IJSVGAttributeXMLSpace = @"xml:space";
NSString* const IJSVGAttributeLang = @"lang";
NSString* const IJSVGAttributeXMLLang = @"xml:lang";
NSString* const IJSVGAttributeTextRendering = @"text-rendering";
NSString* const IJSVGAttributeRotate = @"rotate";
NSString* const IJSVGAttributeTextLength = @"textLength";
NSString* const IJSVGAttributeLengthAdjust = @"lengthAdjust";
NSString* const IJSVGAttributeStartOffset = @"startOffset";
NSString* const IJSVGAttributeMethod = @"method";
NSString* const IJSVGAttributeSpacing = @"spacing";
NSString* const IJSVGAttributeSide = @"side";
NSString* const IJSVGAttributePath = @"path";
NSString* const IJSVGAttributePathLength = @"pathLength";

@interface IJSVGColor (ParserColorCreation)
+ (CGColorRef)colorFromHEXInteger:(NSInteger)hex containsAlphaComponent:(BOOL)containsAlphaComponent;
@end

static NSString* IJSVGParserElementIdentifier(IJSVGXMLNode* element)
{
    IJSVGXMLAttributeList elementAttributeIterator = IJSVGXMLAttributes(element);
    for (IJSVGXMLAttribute* attribute = IJSVGXMLFirstAttribute(&elementAttributeIterator); attribute != NULL; attribute = IJSVGXMLNextAttribute(&elementAttributeIterator)) {
        if (attribute->identifier == IJSVGNodeAttributeID) {
            return IJSVGXMLAttributeValue(attribute);
        }
    }
    return nil;
}

static NSMapTable* IJSVGParserElementMapTable(void)
{
    NSPointerFunctionsOptions options = NSPointerFunctionsOpaqueMemory | NSPointerFunctionsOpaquePersonality;
    return [NSMapTable mapTableWithKeyOptions:options valueOptions:NSPointerFunctionsStrongMemory];
}

typedef struct {
    NSUInteger attribute;
    __unsafe_unretained NSString* value;
} IJSVGParserRawAttribute;

typedef struct {
    NSUInteger attribute;
    CFStringRef value;
} IJSVGParserOwnedAttribute;

static void IJSVGParserReleaseAttributes(IJSVGParserOwnedAttribute* entries, NSUInteger count)
{
    for (NSUInteger index = 0; index < count; index++) {
        CFRelease(entries[index].value);
    }
    free(entries);
}

// Cached entries borrow strings owned by the XML document, which outlives this cache.
// Resolve inherited values separately because each use can have a different
// parent.
@interface IJSVGParserRawAttributes : NSObject {
@public
    IJSVGParserRawAttribute* entries;
    NSUInteger entryCount;
    BOOL hasAttributes;
    NSSet<NSString*>* classNameList;
    IJSVGParserOwnedAttribute* filterEntries;
    NSUInteger filterEntryCount;
    BOOL hasFilterAttributes;
    IJSVGStyleSheetStyle* filterStyle;
    IJSVGStyleSheetStyle* filterInlineStyle;
    NSDictionary<NSString*, NSString*>* filterParameters;
    NSUInteger filterRuleCount;
    IJSVGGeometryLengthCache geometryCache;
    BOOL cachesGeometry;
}

- (instancetype)initWithElement:(IJSVGXMLNode*)element;
@end

@implementation IJSVGParserRawAttributes

- (instancetype)initWithElement:(IJSVGXMLNode*)element
{
    if ((self = [super init]) != nil) {
        IJSVGXMLAttributeList attributes = IJSVGXMLAttributes(element);
        entries = calloc(attributes.count, sizeof(*entries));
        if (attributes.count != 0 && entries == NULL) {
            return nil;
        }
        hasAttributes = attributes.count != 0;
        IJSVGXMLAttributeList attributeIterator = attributes;
        for (IJSVGXMLAttribute* attributeNode = IJSVGXMLFirstAttribute(&attributeIterator); attributeNode != NULL; attributeNode = IJSVGXMLNextAttribute(&attributeIterator)) {
            NSUInteger attribute = NSNotFound;
            NSString* __unsafe_unretained value = nil;
            if (!IJSVGReadXMLAttribute(attributeNode, nil, &attribute, &value, NULL)) {
                continue;
            }
            cachesGeometry |= IJSVGAttributeIsGeometryProperty(attribute);
            entries[entryCount++] = (IJSVGParserRawAttribute) { attribute, value };
            if (attribute == IJSVGNodeAttributeClass) {
                classNameList = IJSVGClassNameList(value);
            }
        }
    }
    return self;
}

- (void)dealloc
{
    free(entries);
    IJSVGParserReleaseAttributes(filterEntries, filterEntryCount);
    IJSVGGeometryLengthCacheDestroy(&geometryCache);
}

@end

static void IJSVGParserCacheFilterAttributes(IJSVGParserRawAttributes* raw, NSString* __unsafe_unretained const attributes[kIJSVGNodeAttributeStorageLength], IJSVGStyleSheetStyle* style, IJSVGStyleSheetStyle* inlineStyle, NSUInteger ruleCount)
{
    NSUInteger count = 0;
    for (NSUInteger index = 0; index < kIJSVGNodeAttributeStorageLength; index++) {
        count += attributes[index] != nil;
    }
    IJSVGParserOwnedAttribute* entries = calloc(count, sizeof(*entries));
    if (count != 0 && entries == NULL) {
        return;
    }
    NSUInteger cursor = 0;
    for (NSUInteger index = 0; index < kIJSVGNodeAttributeStorageLength; index++) {
        if (attributes[index] != nil) {
            entries[cursor++] = (IJSVGParserOwnedAttribute) { index, CFBridgingRetain(attributes[index]) };
        }
    }
    IJSVGParserReleaseAttributes(raw->filterEntries, raw->filterEntryCount);
    raw->filterEntries = entries;
    raw->filterEntryCount = count;
    raw->hasFilterAttributes = YES;
    raw->filterStyle = style;
    raw->filterInlineStyle = inlineStyle;
    raw->filterRuleCount = ruleCount;
    raw->filterParameters = nil;
}

static uint64_t IJSVGParserRestoreFilterAttributes(IJSVGParserRawAttributes* raw, NSString* __unsafe_unretained attributes[kIJSVGNodeAttributeStorageLength])
{
    uint64_t textAttributes = 0;
    memset(attributes, 0, sizeof(*attributes) * kIJSVGNodeAttributeStorageLength);
    const IJSVGParserOwnedAttribute* entries = raw->filterEntries;
    NSUInteger count = raw->filterEntryCount;
    for (NSUInteger index = 0; index < count; index++) {
        attributes[entries[index].attribute] = (__bridge NSString*)entries[index].value;
        textAttributes |= IJSVGTextStyleBit(entries[index].attribute);
    }
    return textAttributes;
}

static NSDictionary<NSString*, NSString*>* IJSVGFilterParametersFromAttributes(NSString* __unsafe_unretained const* attributeValues, Class nodeClass)
{
    NSMutableDictionary<NSString*, NSString*>* parameters = [[NSMutableDictionary alloc] init];
    for (NSString* name in [nodeClass parameterNames]) {
        NSUInteger attribute = IJSVGNodeAttributeForName(name);
        NSString* value = nil;
        if (attribute != NSNotFound && IJSVGParserAttributeHasValue(attributeValues, attribute, &value)) {
            parameters[name] = value;
        }
    }
    return parameters;
}

typedef struct IJSVGDefinitionStyleParent {
    IJSVGXMLNode* element;
    __unsafe_unretained IJSVGGraphicsNode* parent;
    struct IJSVGDefinitionStyleParent* previous;
} IJSVGDefinitionStyleParent;

static IJSVGGraphicsNode* IJSVGDefinitionParentForElement(IJSVGDefinitionStyleParent* context, IJSVGXMLNode* element)
{
    for (; context != NULL; context = context->previous) {
        if (context->element == element) {
            return context->parent;
        }
    }
    return nil;
}

enum {
    IJSVGPlainPrimitiveKeyCapacity = 1024
};

/// Accepts literal values whose meaning cannot depend on CSS or ancestors.
static BOOL IJSVGPlainPrimitiveValue(IJSVGNodeAttribute identifier, const char* bytes, size_t length)
{
    for (size_t index = 0; index < length; index++) {
        char c = bytes[index];
        switch (identifier) {
            case IJSVGNodeAttributeIn:
            case IJSVGNodeAttributeIn2:
            case IJSVGNodeAttributeResult:
                if (c == '(' || c == ';' || c == '\\') {
                    return NO;
                }
                break;
            case IJSVGNodeAttributeMode:
            case IJSVGNodeAttributeType:
            case IJSVGNodeAttributeOperator:
                if (!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '-')) {
                    return NO;
                }
                break;
            default:

                // Numbers only, which excludes keywords such as inherit and
                // CSS functions such as var().
                if (!((c >= '0' && c <= '9') || c == '.' || c == '-' || c == '+' || c == 'e' || c == 'E' || c == ',' || c == ' ' || c == '\t' || c == '\n' || c == '\r')) {
                    return NO;
                }
                break;
        }
    }
    return YES;
}

/// Builds a key from the type and attribute bytes of a childless primitive
/// whose attributes are all plain literals. Returns NO for any other element.
static BOOL IJSVGPlainPrimitiveKey(IJSVGXMLNode* element, uint8_t* key, size_t* length)
{
    IJSVGNodeType type = IJSVGXMLType(element);
    if (type == IJSVGNodeTypeFilterImage || element->childCount != 0) {
        return NO;
    }
    size_t cursor = 0;
    uint32_t header = (uint32_t)type;
    memcpy(key, &header, sizeof(header));
    cursor += sizeof(header);
    IJSVGXMLAttributeList attributes = IJSVGXMLAttributes(element);
    for (IJSVGXMLAttribute* attribute = IJSVGXMLFirstAttribute(&attributes); attribute != NULL; attribute = IJSVGXMLNextAttribute(&attributes)) {
        switch (attribute->identifier) {
            case IJSVGNodeAttributeIn:
            case IJSVGNodeAttributeIn2:
            case IJSVGNodeAttributeResult:
            case IJSVGNodeAttributeMode:
            case IJSVGNodeAttributeType:
            case IJSVGNodeAttributeOperator:
            case IJSVGNodeAttributeValues:
            case IJSVGNodeAttributeK1:
            case IJSVGNodeAttributeK2:
            case IJSVGNodeAttributeK3:
            case IJSVGNodeAttributeK4:
            case IJSVGNodeAttributeDX:
            case IJSVGNodeAttributeDY:
            case IJSVGNodeAttributeStdDeviation:
            case IJSVGNodeAttributeFloodOpacity:
                break;
            default:
                return NO;
        }
        const char* bytes = IJSVGXMLAttributeBytes(attribute);
        size_t valueLength = attribute->value.length;
        uint32_t fields[2] = { (uint32_t)attribute->identifier, (uint32_t)valueLength };
        if (attribute->prefix != NULL || bytes == NULL || cursor + sizeof(fields) + valueLength > IJSVGPlainPrimitiveKeyCapacity || !IJSVGPlainPrimitiveValue(attribute->identifier, bytes, valueLength)) {
            return NO;
        }
        memcpy(key + cursor, fields, sizeof(fields));
        cursor += sizeof(fields);
        memcpy(key + cursor, bytes, valueLength);
        cursor += valueLength;
    }
    *length = cursor;
    return YES;
}

enum {
    IJSVGHexColorCacheCapacity = 512,
    IJSVGHexColorCacheLimit = 256
};

typedef struct {
    CGColorRef color;
    uint32_t rgba;
} IJSVGHexColorEntry;

typedef struct {
    IJSVGHexColorEntry* entries;
    NSUInteger count;
} IJSVGHexColorCache;

static void IJSVGHexColorCacheDestroy(IJSVGHexColorCache* cache)
{
    if (cache->entries != NULL) {
        for (NSUInteger index = 0; index < IJSVGHexColorCacheCapacity; index++) {
            CGColorRelease(cache->entries[index].color);
        }
        free(cache->entries);
    }
    *cache = (IJSVGHexColorCache) { 0 };
}

// At most half full, so every probe terminates at a matching or empty slot.
static IJSVGHexColorEntry* IJSVGHexColorSlot(IJSVGHexColorCache* cache, uint32_t rgba)
{
    if (cache->entries == NULL) {
        return NULL;
    }
    uint32_t hash = rgba * 2654435761U;
    NSUInteger index = (hash ^ (hash >> 16)) & (IJSVGHexColorCacheCapacity - 1);
    while (cache->entries[index].color != NULL && cache->entries[index].rgba != rgba) {
        index = (index + 1) & (IJSVGHexColorCacheCapacity - 1);
    }
    return &cache->entries[index];
}

typedef struct {
    const char* name;
    const char* uri;
    NSUInteger count;
} IJSVGSelectorTypeCount;

static BOOL IJSVGSelectorElementsHaveSameType(const IJSVGXMLNode* first, const IJSVGXMLNode* second)
{
    return strcmp(first->name, second->name) == 0 && strcmp(first->uri ?: "", second->uri ?: "") == 0;
}

// Names borrow immutable XML storage. Compare contents to preserve namespace identity.
static IJSVGSelectorTypeCount* IJSVGSelectorTypeSlot(IJSVGSelectorTypeCount* counts, NSUInteger capacity, const IJSVGXMLNode* element)
{
    const char* name = element->name;
    const char* uri = element->uri ?: "";
    uint64_t hash = IJSVGHashBytes(name, strlen(name)) ^ (IJSVGHashBytes(uri, strlen(uri)) * 31);
    NSUInteger index = hash & (capacity - 1);
    while (counts[index].name != NULL && (strcmp(counts[index].name, name) != 0 || strcmp(counts[index].uri, uri) != 0)) {
        index = (index + 1) & (capacity - 1);
    }
    counts[index].name = name;
    counts[index].uri = uri;
    return &counts[index];
}

enum {
    IJSVGGradientCachePageSize = 256
};

typedef struct {
    IJSVGGradientGeometry* linearGeometry;
    IJSVGGradientGeometry* radialGeometry;
    CFTypeRef stops;
    BOOL linearGeometrySeen;
    BOOL radialGeometrySeen;
    uint8_t stopState;
    BOOL plainStops;
} IJSVGParserGradientEntry;

typedef struct {
    IJSVGParserGradientEntry** pages;
    NSUInteger pageCount;
} IJSVGParserGradientCache;

static void IJSVGParserGradientCacheDestroy(IJSVGParserGradientCache* cache)
{
    for (NSUInteger page = 0; page < cache->pageCount; page++) {
        IJSVGParserGradientEntry* entries = cache->pages[page];
        if (entries == NULL) {
            continue;
        }
        for (NSUInteger index = 0; index < IJSVGGradientCachePageSize; index++) {
            if (entries[index].linearGeometry != NULL) {
                IJSVGGradientGeometryDestroy(entries[index].linearGeometry);
            }
            if (entries[index].radialGeometry != NULL) {
                IJSVGGradientGeometryDestroy(entries[index].radialGeometry);
            }
            if (entries[index].stops != NULL) {
                CFRelease(entries[index].stops);
            }
        }
        free(entries);
    }
    free(cache->pages);
    *cache = (IJSVGParserGradientCache) { 0 };
}

// XML nodes are stable and document owned. Foreign elements simply parse uncached.
static IJSVGParserGradientEntry* IJSVGParserGradientEntryForElement(IJSVGParserGradientCache* cache, IJSVGXMLDocument* document, IJSVGXMLNode* element)
{
    if (element == NULL || element->document != document) {
        return NULL;
    }
    if (cache->pages == NULL) {
        NSUInteger count = ((NSUInteger)document->nodeCount + IJSVGGradientCachePageSize - 1) / IJSVGGradientCachePageSize;
        cache->pages = calloc(count, sizeof(*cache->pages));
        if (cache->pages == NULL) {
            return NULL;
        }
        cache->pageCount = count;
    }
    NSUInteger index = element - document->nodes;
    NSUInteger page = index / IJSVGGradientCachePageSize;
    if (cache->pages[page] == NULL) {
        cache->pages[page] = calloc(IJSVGGradientCachePageSize, sizeof(**cache->pages));
    }
    return cache->pages[page] == NULL ? NULL : &cache->pages[page][index % IJSVGGradientCachePageSize];
}

static void IJSVGParserReplaceCacheValue(CFTypeRef* slot, CFTypeRef value)
{
    if (value != NULL) {
        CFRetain(value);
    }
    if (*slot != NULL) {
        CFRelease(*slot);
    }
    *slot = value;
}

// Selector dictionaries use opaque XML addresses as C keys and own their values.
static CFMutableDictionaryRef IJSVGParserSelectorTableCreate(void)
{
    return CFDictionaryCreateMutable(NULL, 0, NULL, &kCFTypeDictionaryValueCallBacks);
}

static CFTypeRef IJSVGParserSelectorValue(CFDictionaryRef table, IJSVGXMLNode* element)
{
    return table != NULL && element != NULL ? CFDictionaryGetValue(table, element) : NULL;
}

static void IJSVGParserClearSelectorTable(CFMutableDictionaryRef* table)
{
    if (*table != NULL) {
        CFRelease(*table);
    }
    *table = NULL;
}

typedef struct IJSVGInheritedVisit {
    IJSVGXMLNode* element;
    const struct IJSVGInheritedVisit* parent;
    BOOL uncached;
} IJSVGInheritedVisit;

typedef struct {
    CFTypeRef* values;
    NSUInteger count;
} IJSVGResolvedAttributeValues;

static void IJSVGResolvedAttributeValuesDestroy(IJSVGResolvedAttributeValues* values)
{
    for (NSUInteger index = 0; index < values->count; index++) {
        if (values->values[index] != NULL) {
            CFRelease(values->values[index]);
        }
    }
    free(values->values);
}

@interface IJSVGParser () {
    CFTypeRef* _inheritedElements;
    CFMutableDictionaryRef _selectorNodes;
    CFMutableDictionaryRef _selectorScopes;
    const atomic_bool* _cancellation;
    IJSVGCancellationToken* _cancellationToken;
    CFMutableDictionaryRef _inheritedSelectorScopes;
    CFDictionaryRef _selectorScope;
    IJSVGParserGradientCache _gradientCache;
    IJSVGHexColorCache _hexColors;
    CFTypeRef* _rawAttributeCache;
    CFTypeRef* _referenceCache;
    IJSVGDefinitionStyleParent* _definitionStyleParent;
    NSUInteger _gradientStopStyleRuleCount;
    BOOL _gradientStopStylesKnown;
    BOOL _hasGradientStopStyles;
    NSUInteger _linearGradientStyleRuleCount;
    BOOL _linearGradientStylesKnown;
    BOOL _hasLinearGradientStyles;
    IJSVGByteCache* _sharedGradientStops;
    IJSVGByteCache* _plainFilterTemplates;
    IJSVGByteCache* _plainPrimitiveTemplates;
    BOOL _plainFilterStylesKnown;
    BOOL _hasPlainFilterStyles;
    NSUInteger _plainFilterStyleRuleCount;
}
@property (nonatomic) IJSVGParsedPathCache* parsedPathCache;
@property (nonatomic) NSUInteger inlineStyleCost;
@property (nonatomic, strong) NSMutableDictionary<NSString*, NSArray<NSString*>*>* parsedFilterReferences;
@property (nonatomic, strong) NSMutableDictionary<Class, IJSVGBitFlags*>* allowedAttributesByClass;
@property (nonatomic, strong) NSMutableDictionary<id, id>* parsedColors;
@property (nonatomic, strong) NSMutableDictionary<NSString*, NSArray<IJSVGTransform*>*>* parsedSVGTransforms;
@property (nonatomic, strong) NSMutableDictionary<NSString*, NSArray<IJSVGTransform*>*>* parsedCSSTransforms;
@property (nonatomic, strong) NSMapTable<id, IJSVGReference*>* references;
@property (nonatomic, strong) NSMutableDictionary<NSString*, IJSVGReference*>* referenceValues;
@property (nonatomic, strong) IJSVGInheritedElement* attributeInput;
@property (nonatomic) IJSVGXMLNode* lastParsedStyleElement;
@property (nonatomic, strong) NSMutableDictionary<NSString*, IJSVGStyleSheetStyle*>* inlineStyles;
@property (nonatomic, strong) NSMutableSet<NSString*>* activeFilterReferences;
@property (nonatomic, strong) NSMutableSet<NSString*>* activeReferences;
@property (nonatomic, strong) NSMutableDictionary<NSString*, NSMutableArray<void (^)(IJSVGNode*)>*>* pendingStylePaints;
@property (nonatomic, strong) NSMapTable<id, IJSVGGraphicsNode*>* styleAncestors;
@property (nonatomic, strong) NSMapTable<IJSVGNode*, NSString*>* inheritedPathData;
@property (nonatomic, strong) NSMapTable<IJSVGNode*, NSDictionary<NSString*, id>*>* customProperties;
@end

@implementation IJSVGParser

- (void)clearInheritedElements
{
    if (_inheritedElements != NULL) {
        for (uint32_t index = 0; index < _document->nodeCount; index++) {
            if (_inheritedElements[index] != NULL) {
                CFRelease(_inheritedElements[index]);
            }
        }
        free(_inheritedElements);
        _inheritedElements = NULL;
    }
}

- (void)clearRawAttributeCache
{
    if (_rawAttributeCache == NULL) {
        return;
    }
    for (uint32_t index = 0; index < _document->nodeCount; index++) {
        CFTypeRef value = _rawAttributeCache[index];
        if (value != NULL && value != kCFNull) {
            CFRelease(value);
        }
    }
    free(_rawAttributeCache);
    _rawAttributeCache = NULL;
}

- (void)clearReferenceCache
{
    if (_referenceCache != NULL) {
        for (uint32_t index = 0; index < _document->nodeCount; index++) {
            if (_referenceCache[index] != NULL) {
                CFRelease(_referenceCache[index]);
            }
        }
        free(_referenceCache);
        _referenceCache = NULL;
    }
    self.references = nil;
}

- (CFTypeRef*)referenceSlotForElement:(IJSVGXMLNode*)element
{
    if (element == NULL || element->document != _document) {
        return NULL;
    }
    if (_referenceCache == NULL) {
        _referenceCache = calloc(_document->nodeCount, sizeof(*_referenceCache));
    }
    return _referenceCache == NULL ? NULL : &_referenceCache[element - _document->nodes];
}

- (void)dealloc
{
    IJSVGParserClearSelectorTable(&_selectorNodes);
    IJSVGParserClearSelectorTable(&_selectorScopes);
    IJSVGParserClearSelectorTable(&_inheritedSelectorScopes);
    [self clearInheritedElements];
    IJSVGParserGradientCacheDestroy(&_gradientCache);
    IJSVGHexColorCacheDestroy(&_hexColors);
    IJSVGByteCacheDestroy(_sharedGradientStops);
    IJSVGByteCacheDestroy(_plainFilterTemplates);
    IJSVGByteCacheDestroy(_plainPrimitiveTemplates);
    IJSVGParsedPathCacheDestroy(_parsedPathCache);
    [self clearRawAttributeCache];
    [self clearReferenceCache];
    IJSVGXMLDocumentDestroy(_document);
    if (_detachedReferences != NULL) {
        CFRelease(_detachedReferences);
    }
}

+ (IJSVGParser*)parserForFileURL:(NSURL*)aURL
{
    return [self.class parserForFileURL:aURL error:nil];
}

+ (IJSVGParser*)parserForFileURL:(NSURL*)aURL error:(NSError**)error
{
    return [[self.class alloc] initWithFileURL:aURL error:error];
}

- (id)initWithSVGString:(NSString*)string fileURL:(NSURL*)aURL error:(NSError**)error
{
    NSData* data = [string dataUsingEncoding:NSUTF8StringEncoding];
    return [self initWithSVGData:data fileURL:aURL error:error];
}

// Preserves ordinary parsing without a token.
- (id)initWithSVGData:(NSData*)data fileURL:(NSURL*)aURL error:(NSError**)error
{
    return [self initWithSVGData:data fileURL:aURL cancellationToken:nil error:error];
}

// Retains the token while the XML and graphics tree borrow its atomic flag.
- (id)initWithSVGData:(NSData*)data fileURL:(NSURL*)aURL cancellationToken:(IJSVGCancellationToken*)token error:(NSError**)error
{
    if ((self = [super init]) != nil) {
        _fileURL = aURL;
        if (token != nil) {
            _cancellationToken = token;
            _cancellation = [token cancellationFlag];
        }
        _document = IJSVGXMLDocumentCreateWithCancellation(data.bytes, data.length, _cancellation);
        if (_document == NULL) {
            [self _handleErrorWithCode:self.isCancelled ? IJSVGErrorCancelled : IJSVGErrorParsingFile error:error];
            return nil;
        }
        if (![self _validateParse:error]) {
            return nil;
        }
    }
    return self;
}

+ (BOOL)isDataSVG:(NSData*)data
{
    IJSVGXMLDocument* document = IJSVGXMLDocumentCreate(data.bytes, data.length);
    BOOL valid = IJSVGXMLType(IJSVGXMLRoot(document)) == IJSVGNodeTypeSVG;
    IJSVGXMLDocumentDestroy(document);
    return valid;
}

// Preserves file loading without cancellation for existing callers.
- (id)initWithFileURL:(NSURL*)aURL error:(NSError**)error
{
    return [self initWithFileURL:aURL cancellationToken:nil error:error];
}

// Checks the token before opening a file or consuming its contents.
- (id)initWithFileURL:(NSURL*)aURL cancellationToken:(IJSVGCancellationToken*)token error:(NSError**)error
{
    if (token.isCancelled) {
        return [self _handleErrorWithCode:IJSVGErrorCancelled error:error];
    }
    NSError* anError = nil;
    NSData* data = [NSData dataWithContentsOfURL:aURL options:NSDataReadingMappedIfSafe error:&anError];

    // error reading file
    if (data == nil) {
        return [self _handleErrorWithCode:IJSVGErrorReadingFile error:error];
    }

    return [self initWithSVGData:data fileURL:aURL cancellationToken:token error:error];
}

- (void*)_handleErrorWithCode:(NSUInteger)code error:(NSError**)error
{
    if (error != nil) {
        *error = [[NSError alloc] initWithDomain:IJSVGErrorDomain code:code userInfo:nil];
    }
    return nil;
}

- (BOOL)_validateParse:(NSError**)error
{
    if (IJSVGXMLType(IJSVGXMLRoot(_document)) != IJSVGNodeTypeSVG || _rootNode.viewBox.size.isZeroSize == YES) {
        if (error != NULL) {
            *error = [[NSError alloc] initWithDomain:IJSVGErrorDomain code:IJSVGErrorParsingSVG userInfo:nil];
        }
        return NO;
    }
    return YES;
}

// Reads the shared token without changing parser state.
- (BOOL)isCancelled
{
    return IJSVGCancellationIsCancelled(_cancellation);
}

// Shares the parser owned state with internal definition traversal.
- (const atomic_bool*)parsingCancellation
{
    return _cancellation;
}

// Returns a complete tree or nil once cancellation has been observed.
- (IJSVGRootNode*)rootNodeWithSize:(CGSize)size
{
    __weak IJSVGParser* weakSelf = self;
    [self beginWithSetup:^{
        IJSVGParser* strongSelf = weakSelf;
        strongSelf->_rootSize = CGSizeEqualToSize(CGSizeZero, size) == YES ? IJSVG_SIZE_DEFAULT_CLIENT : size;
    }];
    return _rootNode;
}

// Reads dimensions with the same root attribute and CSS resolution as rendering.
- (IJSVGUnitSize*)intrinsicSize
{
    _rootSize = IJSVG_SIZE_DEFAULT_CLIENT;
    [self beginWithSetup:nil recursive:NO];
    return _rootNode.intrinsicSize.copy;
}

// Builds the complete graphics tree for rendering callers.
- (void)beginWithSetup:(dispatch_block_t __nullable)setup
{
    [self beginWithSetup:setup recursive:YES];
}

// Shares parser setup and cleanup while allowing root sizing without children.
- (void)beginWithSetup:(dispatch_block_t __nullable)setup recursive:(BOOL)recursive
{
    if (IJSVGCancellationIsCancelled(_cancellation)) {
        _rootNode = nil;
        return;
    }

    // setup basics to begin with
    _styleSheet = [[IJSVGStyleSheet alloc] init];
    IJSVGThreadManager* manager = IJSVGThreadManager.currentManager;
    _threadManager = manager;
    _commandDataStream = manager.pathDataStream;
    if (_detachedReferences != NULL) {
        CFRelease(_detachedReferences);
    }
    CFDictionaryKeyCallBacks identifierCallbacks = kCFTypeDictionaryKeyCallBacks;
    identifierCallbacks.hash = IJSVGParserIdentifierHash;
    _detachedReferences = CFDictionaryCreateMutable(NULL, 0, &identifierCallbacks, NULL);
    self.activeReferences = [[NSMutableSet alloc] init];
    self.pendingStylePaints = [[NSMutableDictionary alloc] init];
    IJSVGParserClearSelectorTable(&_selectorNodes);
    _selectorScope = NULL;
    IJSVGParserClearSelectorTable(&_selectorScopes);
    self.inlineStyles = nil;
    self.parsedColors = nil;
    IJSVGHexColorCacheDestroy(&_hexColors);
    self.parsedFilterReferences = nil;
    self.allowedAttributesByClass = nil;
    _gradientStopStylesKnown = NO;
    _linearGradientStylesKnown = NO;
    self.parsedSVGTransforms = nil;
    self.parsedCSSTransforms = nil;
    [self clearRawAttributeCache];
    self.lastParsedStyleElement = nil;
    [self clearReferenceCache];
    self.referenceValues = nil;
    [self clearInheritedElements];
    self.attributeInput = nil;
    IJSVGParserClearSelectorTable(&_inheritedSelectorScopes);
    IJSVGByteCacheDestroy(_sharedGradientStops);
    _sharedGradientStops = NULL;
    IJSVGByteCacheDestroy(_plainFilterTemplates);
    _plainFilterTemplates = NULL;
    IJSVGByteCacheDestroy(_plainPrimitiveTemplates);
    _plainPrimitiveTemplates = NULL;
    _plainFilterStylesKnown = NO;
    IJSVGParserGradientCacheDestroy(&_gradientCache);
    self.styleAncestors = IJSVGParserElementMapTable();
    self.inheritedPathData = nil;
    self.customProperties = nil;
    _definitionStyleParent = NULL;
    if (setup != nil) {
        setup();
    }
    _rootNode = [[IJSVGRootNode alloc] init];
    IJSVGMarkBuiltInNode(_rootNode, IJSVGNodeTypeSVG);
    _rootNode.clientSize = _rootSize;
    IJSVGNodeDeferredAttributes deferredAttributes = { 0 };
    [self parseSVGElement:IJSVGXMLRoot(_document) ontoNode:_rootNode parentNode:nil deferredAttributes:&deferredAttributes recursive:recursive];
    if (!IJSVGCancellationIsCancelled(_cancellation)) {
        IJSVGApplyDeferredAttributes(&deferredAttributes, _rootNode, self, IJSVGXMLRoot(_document));
    }
    if (!IJSVGCancellationIsCancelled(_cancellation)) {
        [_rootNode postProcess];
        _rootNode.styleAncestors = self.styleAncestors.objectEnumerator.allObjects;
    }
    if (IJSVGCancellationIsCancelled(_cancellation)) {
        _rootNode = nil;
    }
    self.inlineStyles = nil;
    self.parsedColors = nil;
    IJSVGHexColorCacheDestroy(&_hexColors);
    self.parsedFilterReferences = nil;
    self.allowedAttributesByClass = nil;
    self.parsedSVGTransforms = nil;
    self.parsedCSSTransforms = nil;
    [self clearRawAttributeCache];
    self.lastParsedStyleElement = nil;
    [self clearReferenceCache];
    self.referenceValues = nil;
    [self clearInheritedElements];
    self.attributeInput = nil;
    IJSVGParserClearSelectorTable(&_inheritedSelectorScopes);
    IJSVGByteCacheDestroy(_sharedGradientStops);
    _sharedGradientStops = NULL;
    IJSVGByteCacheDestroy(_plainFilterTemplates);
    _plainFilterTemplates = NULL;
    IJSVGByteCacheDestroy(_plainPrimitiveTemplates);
    _plainPrimitiveTemplates = NULL;
    _plainFilterStylesKnown = NO;
    IJSVGParserGradientCacheDestroy(&_gradientCache);
    IJSVGParserClearSelectorTable(&_selectorScopes);
    if (_detachedReferences != NULL) {
        CFRelease(_detachedReferences);
    }
    _detachedReferences = NULL;
}

- (IJSVGRootNode*)rootNode:(BOOL)recursive
{
    IJSVGNodeDeferredAttributes deferredAttributes = { 0 };
    IJSVGRootNode* node = [[IJSVGRootNode alloc] init];
    IJSVGMarkBuiltInNode(node, IJSVGNodeTypeSVG);
    node.clientSize = _rootSize;
    [self parseSVGElement:IJSVGXMLRoot(_document) ontoNode:node parentNode:nil deferredAttributes:&deferredAttributes recursive:recursive];
    IJSVGApplyDeferredAttributes(&deferredAttributes, node, self, IJSVGXMLRoot(_document));
    [node postProcess];
    node.styleAncestors = self.styleAncestors.objectEnumerator.allObjects;
    return node;
}

// Scans definitions with periodic cancellation checks.
- (void)computeDefsForElement:(IJSVGXMLNode*)element parentNode:(IJSVGGraphicsNode*)parentNode
{
    if (IJSVGXMLChildCount(element) == 0) {
        return;
    }
    for (IJSVGXMLNode* childElement = IJSVGXMLFirstChild(element); childElement != NULL; childElement = IJSVGXMLNext(childElement)) {
        if (IJSVGCancellationIsCancelled(_cancellation)) {
            break;
        }
        IJSVGNodeType type = IJSVGXMLType(childElement);
        if (type != IJSVGNodeTypeDef) {
            continue;
        }
        [self parseDefElement:childElement parentNode:_rootNode recursive:YES];
    }
}

- (void)inferDefaultIntrinsicSizeAndViewBoxForRootNode:(IJSVGRootNode*)node
{
    if (node.intrinsicSize != nil) {
        return;
    }

    IJSVGUnitLength* width = node.width;
    IJSVGUnitLength* height = node.height;

    // We already have a width and a height, use those.
    if (width != nil && height != nil) {
        node.intrinsicSize = [IJSVGUnitSize sizeWithWidth:width height:height];
        return;
    }

    CGSize defaultSize = IJSVG_SIZE_DEFAULT_CLIENT;
    CGFloat ratio = defaultSize.width / defaultSize.height;

    if (width != nil && height == nil) {
        height = [IJSVGUnitLength unitWithFloat:width.value * ratio];
    } else if (width == nil && height != nil) {
        width = [IJSVGUnitLength unitWithFloat:height.value * ratio];
    } else {
        width = IJSVGDefaultViewportWidthUnitLength;
        height = IJSVGDefaultViewportHeightUnitLength;
    }
    node.intrinsicSize = [IJSVGUnitSize sizeWithWidth:width height:height];
    if (node.viewBox == nil) {
        node.viewBox = [IJSVGUnitRect rectWithOrigin:IJSVGUnitPoint.zeroPoint size:node.intrinsicSize.copy];
        node.viewBoxWasInferred = YES;
    }
}

- (void)computeViewBoxForRootNode:(IJSVGRootNode*)node
{
    if (node.viewBox == nil && (node.width != nil || node.height != nil)) {
        IJSVGUnitLength* width = node.width ?: node.height;
        IJSVGUnitLength* height = node.height ?: node.width;
        IJSVGUnitSize* size = [IJSVGUnitSize sizeWithWidth:width height:height];
        node.viewBox = [IJSVGUnitRect rectWithOrigin:IJSVGUnitPoint.zeroPoint size:size];
        node.viewBoxWasInferred = YES;
    }

    if (node.viewBox == nil) {
        return;
    }

    IJSVGIntrinsicDimensions dimensions = IJSVGIntrinsicDimensionNone;
    IJSVGUnitLength* wl = node.viewBox.size.width;
    IJSVGUnitLength* hl = node.viewBox.size.height;
    if (node.width != nil) {
        dimensions |= IJSVGIntrinsicDimensionWidth;
        wl = node.width;
    }
    if (node.height != nil) {
        dimensions |= IJSVGIntrinsicDimensionHeight;
        hl = node.height;
    }

    node.intrinsicDimensions = dimensions;
    node.intrinsicSize = [IJSVGUnitSize sizeWithWidth:wl height:hl];
}

- (IJSVGStyleSheetStyle*)parsedInlineStyleForValue:(NSString*)value
{
    if (_inlineStyles == nil) {
        _inlineStyles = [[NSMutableDictionary alloc] init];
        _inlineStyleCost = 0;
    }
    IJSVGStyleSheetStyle* style = [_inlineStyles objectForKey:value];
    if (style == nil) {
        style = [IJSVGStyleSheetStyle parseStyleString:value];
        NSUInteger cost = value.length * sizeof(unichar);
        if (_inlineStyles.count < 1024 && cost <= 1024 * 1024 - _inlineStyleCost) {
            [_inlineStyles setObject:style forKey:value];
            _inlineStyleCost += cost;
        }
    }
    return style;
}

- (IJSVGBitFlags*)allowedAttributesForNodeClass:(Class)nodeClass
{
    IJSVGBitFlags* attributes = _allowedAttributesByClass[nodeClass];
    if (attributes == nil) {
        attributes = [nodeClass computedAllowedAttributes];
        if (_allowedAttributesByClass == nil) {
            _allowedAttributesByClass = [[NSMutableDictionary alloc] init];
        }
        _allowedAttributesByClass[(id<NSCopying>)nodeClass] = attributes;
    }
    return attributes;
}

// The following method is highly tuned for performance rather than readability.
// The common use form has only identity, a reference and an optional fill.
// Validate all attributes before applying anything. CSS and richer uses keep
// the general cascade, including variables and handling of qualified attributes.
- (BOOL)applyPlainUseAttributes:(IJSVGXMLNode*)element toNode:(IJSVGUse*)node
{
    IJSVGXMLAttribute* identifier = NULL;
    IJSVGXMLAttribute* fill = NULL;
    IJSVGXMLAttributeList attributes = IJSVGXMLAttributes(element);
    for (IJSVGXMLAttribute* attribute = IJSVGXMLFirstAttribute(&attributes); attribute != NULL; attribute = IJSVGXMLNextAttribute(&attributes)) {
        switch (attribute->identifier) {
            case IJSVGNodeAttributeID:
                identifier = attribute;
                break;
            case IJSVGNodeAttributeFill:
                fill = attribute;
                break;
            case IJSVGNodeAttributeHref:
            case IJSVGNodeAttributeXLink:
                break;
            default:
                return NO;
        }
    }
    NSString* fillValue = IJSVGXMLAttributeValue(fill);
    if (IJSVGCSSValueMayContainVariables(fillValue)) {
        return NO;
    }
    NSString* nodeID = IJSVGXMLAttributeValue(identifier);
    if (nodeID.length != 0) {
        node.identifier = nodeID;
        [self detachElement:element withIdentifier:nodeID];
    }
    node.reference = [self referenceForElement:element];
    if (fillValue.length != 0) {
        [self applyPaintValue:fillValue node:node element:element stroke:NO];
    }
    return YES;
}

- (void)computeAttributesFromElement:(IJSVGXMLNode*)element onNode:(IJSVGNode*)node ignoredAttributes:(IJSVGBitFlags*)ignoringAttributes deferredAttributes:(IJSVGNodeDeferredAttributes*)deferredAttributes
{
    IJSVGInheritedElement* input = _attributeInput;
    if (input != nil && input.element != element) {
        input = nil;
    }
    IJSVGGraphicsNode* definitionParent = input.hasReference ? nil : IJSVGDefinitionParentForElement(_definitionStyleParent, element);
    if (definitionParent != nil) {
        node.styleParent = definitionParent;
    }
    if (IJSVGBuiltInNodeType(node) == IJSVGNodeTypeUse && _styleSheet.ruleCount == 0 && ignoringAttributes == nil && input == nil && [self applyPlainUseAttributes:element toNode:(IJSVGUse*)node]) {
        return;
    }
    if (IJSVGBuiltInNodeType(node) == IJSVGNodeTypePath && _styleSheet.ruleCount == 0 && ignoringAttributes == nil && input == nil) {
        IJSVGXMLAttribute* data = NULL;
        IJSVGXMLAttribute* identifier = NULL;
        BOOL plain = YES;
        IJSVGXMLAttributeList elementAttributeIterator = IJSVGXMLAttributes(element);
        for (IJSVGXMLAttribute* attribute = IJSVGXMLFirstAttribute(&elementAttributeIterator); attribute != NULL; attribute = IJSVGXMLNextAttribute(&elementAttributeIterator)) {
            if (attribute->identifier == IJSVGNodeAttributeD) {
                data = attribute;
            } else if (attribute->identifier == IJSVGNodeAttributeID) {
                identifier = attribute;
            } else {
                plain = NO;
                break;
            }
        }
        if (plain && !IJSVGCSSValueMayContainVariables(IJSVGXMLAttributeValue(data))) {
            NSString* nodeID = IJSVGXMLAttributeValue(identifier);
            if (nodeID.length != 0) {
                node.identifier = nodeID;
                [self detachElement:element withIdentifier:nodeID];
            }
            if (data != NULL && data->value.length != 0) {
                [self applyPathBytes:IJSVGXMLAttributeBytes(data) length:data->value.length toNode:(IJSVGPath*)node];
                ((IJSVGPath*)node).markerPathData = IJSVGXMLAttributeValue(data);
            }
            return;
        }
    }

    // Coordinate only gradients need no style cascade. Their coordinates are
    // resolved by parseGradient after the stop children have been constructed.
    // Rules that cannot set any gradient attribute leave the cascade empty.
    if (node.type == IJSVGNodeTypeLinearGradient && ignoringAttributes == nil && ![self hasLinearGradientStyles]) {
        IJSVGXMLAttributeList attributes = input != nil ? input.attributes : IJSVGXMLAttributes(element);
        NSString* identifier = nil;
        BOOL plainGradient = YES;
        IJSVGXMLAttributeList attributeIterator = attributes;
        for (IJSVGXMLAttribute* attribute = IJSVGXMLFirstAttribute(&attributeIterator); attribute != NULL; attribute = IJSVGXMLNextAttribute(&attributeIterator)) {
            IJSVGNodeAttribute attributeIdentifier = attribute->identifier;
            if (attributeIdentifier == IJSVGNodeAttributeID) {
                identifier = IJSVGXMLAttributeValue(attribute);
            } else if (attributeIdentifier != IJSVGNodeAttributeX1 && attributeIdentifier != IJSVGNodeAttributeX2 && attributeIdentifier != IJSVGNodeAttributeY1 && attributeIdentifier != IJSVGNodeAttributeY2) {
                plainGradient = NO;
                break;
            }
        }
        if (plainGradient) {
            if (identifier.length != 0) {
                node.identifier = identifier;
                [self detachElement:element withIdentifier:identifier];
            }
            return;
        }
    }

    // Plain stops have no cascade to resolve. Avoid allocating reference caches
    // and resolving the general node attribute set for these small leaf nodes.
    if (node.type == IJSVGNodeTypeStop && _styleSheet.ruleCount == 0 && ignoringAttributes == nil) {
        IJSVGXMLAttributeList attributes = input != nil ? input.attributes : IJSVGXMLAttributes(element);
        BOOL plainStop = YES;
        IJSVGXMLAttributeList attributeIterator = attributes;
        for (IJSVGXMLAttribute* attribute = IJSVGXMLFirstAttribute(&attributeIterator); attribute != NULL; attribute = IJSVGXMLNextAttribute(&attributeIterator)) {
            IJSVGNodeAttribute identifier = attribute->identifier;
            if (identifier != IJSVGNodeAttributeOffset && identifier != IJSVGNodeAttributeStopColor && identifier != IJSVGNodeAttributeStopOpacity) {
                plainStop = NO;
                break;
            }
        }
        if (plainStop) {
            [(IJSVGStop*)node consumeXMLAttributes:attributes parser:self];
            return;
        }
    }
    __attribute__((objc_precise_lifetime)) IJSVGParserRawAttributes* raw = nil;

    // XML positions provide direct cache slots for repeated references.
    if (input == nil && element->document == _document && (self.activeReferences.count != 0 || self.activeFilterReferences.count != 0)) {
        if (_rawAttributeCache == NULL) {
            _rawAttributeCache = calloc(_document->nodeCount, sizeof(*_rawAttributeCache));
        }
        if (_rawAttributeCache != NULL) {
            CFTypeRef* slot = &_rawAttributeCache[element - _document->nodes];
            if (*slot == kCFNull) {
                raw = [[IJSVGParserRawAttributes alloc] initWithElement:element];
                *slot = CFBridgingRetain(raw);
            } else if (*slot != NULL) {
                raw = (__bridge IJSVGParserRawAttributes*)*slot;
            } else {
                // The first visit needs no allocated attribute record.
                *slot = kCFNull;
            }
        }
    }
    IJSVGXMLAttributeList elementAttributes = raw == nil ? (input != nil ? input.attributes : IJSVGXMLAttributes(element)) : (IJSVGXMLAttributeList) { 0 };
    NSUInteger attributeCount = raw != nil ? raw->entryCount : elementAttributes.count;
    BOOL hasStyleSheetRules = _styleSheet.ruleCount != 0;
    BOOL hasAttributes = raw != nil ? raw->hasAttributes : attributeCount != 0;
    if (!hasAttributes && hasStyleSheetRules == NO) {
        return;
    }

    IJSVGNodeType builtInType = IJSVGBuiltInNodeType(node);
    IJSVGBitFlags* activeAttributes = builtInType != IJSVGNodeTypeNotFound ? IJSVGBuiltInAllowedAttributes(builtInType) : [self allowedAttributesForNodeClass:node.class];
    if (ignoringAttributes != nil) {
        IJSVGBitFlags* attributes = [[IJSVGBitFlags alloc] initWithLength:kIJSVGNodeAttributeStorageLength];
        [attributes addBits:activeAttributes];
        for (int i = 0; i < kIJSVGNodeAttributeStorageLength; i++) {
            if ([ignoringAttributes bitIsSet:i] == YES) {
                [attributes unsetBit:i];
            }
        }
        activeAttributes = attributes;
    }

    NSString* __unsafe_unretained attributeValues[kIJSVGNodeAttributeStorageLength] = { nil };
    NSUInteger variableAttributes[kIJSVGNodeAttributeStorageLength];
    NSUInteger variableAttributeCount = 0;
    uint64_t textAttributes = 0;
    BOOL plainPath = IJSVGBuiltInNodeType(node) == IJSVGNodeTypePath && !hasStyleSheetRules && ignoringAttributes == nil;
    BOOL plainUse = IJSVGBuiltInNodeType(node) == IJSVGNodeTypeUse && !hasStyleSheetRules && ignoringAttributes == nil;
    BOOL supportsReference = [activeAttributes bitIsSet:IJSVGNodeAttributeHref];
    CFTypeRef* referenceSlot = supportsReference ? [self referenceSlotForElement:element] : NULL;
    IJSVGReference* reference = nil;
    if (supportsReference) {
        reference = referenceSlot != NULL ? (__bridge IJSVGReference*)*referenceSlot : [_references objectForKey:IJSVGXMLKey(element)];
    }
    IJSVGReferenceAttributes referenceAttributes = { nil, nil, nil };
    IJSVGReferenceAttributes* referenceInput = supportsReference && reference == nil ? &referenceAttributes : NULL;
    if (raw != nil && referenceInput != NULL) {
        reference = [self referenceForElement:element];
        referenceInput = NULL;
    }

    if (raw != nil) {
        const IJSVGParserRawAttribute* entries = raw->entries;
        const int* allowed = activeAttributes.storage;
        NSUInteger allowedCount = MAX(0, activeAttributes.length);
        for (NSUInteger index = 0; index < attributeCount; index++) {
            NSUInteger attribute = entries[index].attribute;
            if (attribute < allowedCount && allowed[attribute] == 1) {
                attributeValues[attribute] = entries[index].value;
                plainPath &= attribute == IJSVGNodeAttributeID || attribute == IJSVGNodeAttributeD;
                plainUse &= attribute == IJSVGNodeAttributeID || attribute == IJSVGNodeAttributeHref || attribute == IJSVGNodeAttributeXLink || attribute == IJSVGNodeAttributeFill;
                textAttributes |= IJSVGTextStyleBit(attribute);
                if (IJSVGAttributeSupportsVariables(attribute) && IJSVGCSSValueMayContainVariables(entries[index].value)) {
                    variableAttributes[variableAttributeCount++] = attribute;
                }
            }
        }
    } else {
        IJSVGXMLAttributeList elementAttributeIterator = elementAttributes;
        for (IJSVGXMLAttribute* attributeNode = IJSVGXMLFirstAttribute(&elementAttributeIterator); attributeNode != NULL; attributeNode = IJSVGXMLNextAttribute(&elementAttributeIterator)) {
            NSUInteger attribute = NSNotFound;
            NSString* __unsafe_unretained value = nil;
            if (IJSVGReadXMLAttribute(attributeNode, activeAttributes, &attribute, &value, referenceInput)) {
                attributeValues[attribute] = value;
                plainPath &= attribute == IJSVGNodeAttributeID || attribute == IJSVGNodeAttributeD;
                plainUse &= attribute == IJSVGNodeAttributeID || attribute == IJSVGNodeAttributeHref || attribute == IJSVGNodeAttributeXLink || attribute == IJSVGNodeAttributeFill;
                textAttributes |= IJSVGTextStyleBit(attribute);
                if (IJSVGAttributeSupportsVariables(attribute) && IJSVGCSSValueMayContainVariables(value)) {
                    variableAttributes[variableAttributeCount++] = attribute;
                }
            }
        }
    }

    if (referenceInput != NULL) {
        reference = [self referenceFromAttributes:referenceInput];
        if (referenceSlot != NULL) {
            *referenceSlot = CFBridgingRetain(reference);
        } else {
            if (_references == nil) {
                _references = IJSVGParserElementMapTable();
            }
            [_references setObject:reference forKey:IJSVGXMLKey(element)];
        }
    }
    NSString* value = nil;
    if (IJSVGParserAttributeHasValue(attributeValues, IJSVGNodeAttributeID, &value)) {
        node.identifier = value;
        [self detachElement:element withIdentifier:value];
    }

    // Bare paths and references with only a fill have no style cascade or
    // other local presentation to resolve. Keep their normal parent links,
    // reference handling and path cache while skipping the empty stages.
    if ((plainPath || plainUse) && variableAttributeCount == 0) {
        if (plainPath) {
            NSString* pathData = IJSVGAttributeValue(attributeValues, IJSVGNodeAttributeD);
            if (pathData != nil) {
                [self applyPathValue:pathData toNode:node css:NO fallback:pathData];
            }
        } else {
            ((IJSVGUse*)node).reference = reference;
            __attribute__((cleanup(IJSVGReleaseGeometryLengths))) IJSVGNodeParsingContext context = { .deferredAttributes = deferredAttributes, .reference = reference, .parser = self, .element = element, .values = attributeValues };
            IJSVGParsePaintAttributes((IJSVGUse*)node, &context);
        }
        return;
    }

    if (IJSVGParserAttributeHasValue(attributeValues, IJSVGNodeAttributeClass, &value)) {
        node.className = value;
        node.classNameList = raw != nil ? raw->classNameList : IJSVGClassNameList(value);
    }

    // Presentation shorthand has lower priority than CSS and explicit longhands.
    for (NSUInteger attribute = IJSVGNodeAttributeMarkerStart; attribute <= IJSVGNodeAttributeMarkerEnd; attribute++) {
        if (attributeValues[attribute] == nil) {
            attributeValues[attribute] = attributeValues[IJSVGNodeAttributeMarker];
        }
    }

    NSString* attributePathData = IJSVGAttributeValue(attributeValues, IJSVGNodeAttributeD);
    BOOL isFilterPrimitive = (node.nodeTraits & IJSVGNodeTypeTraitFilterPrimitive) != 0;

    // Reuse declarations while resolving inherited values on each new node.
    BOOL cacheFilterAttributes = raw != nil && ignoringAttributes == nil && _selectorScope == NULL && (isFilterPrimitive || node.type == IJSVGNodeTypeFilter);
    NSUInteger styleRuleCount = _styleSheet.ruleCount;
    BOOL reuseFilterAttributes = cacheFilterAttributes && raw->hasFilterAttributes && raw->filterRuleCount == styleRuleCount;
    __attribute__((objc_precise_lifetime)) IJSVGStyleSheetStyle* styleSheet = nil;
    __attribute__((objc_precise_lifetime)) IJSVGStyleSheetStyle* nodeStyle = nil;
    if (reuseFilterAttributes) {
        textAttributes = IJSVGParserRestoreFilterAttributes(raw, attributeValues);
        styleSheet = raw->filterStyle;
        nodeStyle = raw->filterInlineStyle;
    } else {
        styleSheet = hasStyleSheetRules == YES ? [_styleSheet styleForNode:(id<IJSVGStyleSheetSelectorNode>)[self selectorNodeForElement:element] ?: node] : nil;

        if (IJSVGParserAttributeHasValue(attributeValues, IJSVGNodeAttributeStyle, &value)) {
            nodeStyle = [self parsedInlineStyleForValue:value];
        }

        if (cacheFilterAttributes) {
            IJSVGParserCacheFilterAttributes(raw, attributeValues, styleSheet, nodeStyle, styleRuleCount);
        }
    }
    NSDictionary<NSString*, id>* customProperties = [self customPropertiesForNode:node style:styleSheet inlineStyle:nodeStyle];
    IJSVGStyleSheetStyle* resolvedStyle = [styleSheet styleByResolvingVariables:customProperties];
    IJSVGStyleSheetStyle* resolvedInline = [nodeStyle styleByResolvingVariables:customProperties];
    BOOL resolvedVariables = resolvedStyle != styleSheet || resolvedInline != nodeStyle;
    if (resolvedVariables) {
        styleSheet = resolvedStyle;
        nodeStyle = resolvedInline;
    }
    nodeStyle = [nodeStyle styleByRemovingLayerReverts];
    textAttributes |= IJSVGStoreCascadedStyleAttributes(styleSheet, nodeStyle, activeAttributes, attributeValues);
    __attribute__((cleanup(IJSVGResolvedAttributeValuesDestroy))) IJSVGResolvedAttributeValues resolvedAttributeValues = { 0 };
    if (variableAttributeCount != 0) {
        resolvedAttributeValues.values = calloc(variableAttributeCount, sizeof(*resolvedAttributeValues.values));
        if (resolvedAttributeValues.values == NULL) {
            [NSException raise:NSMallocException format:@"Cannot retain resolved SVG attributes"];
        }
        resolvedAttributeValues.count = variableAttributeCount;
        for (NSUInteger index = 0; index < variableAttributeCount; index++) {
            NSUInteger attribute = variableAttributes[index];
            NSString* source = attributeValues[attribute];
            if (!IJSVGCSSValueMayContainVariables(source)) {
                continue;
            }
            NSString* resolved = IJSVGCSSResolveVariables(source, customProperties);
            resolved = IJSVGCSSResolvedPaintValue(resolved, attribute);
            resolvedAttributeValues.values[index] = CFBridgingRetain(resolved ?: @"");
            attributeValues[attribute] = resolved ?: @"";
        }
    }
    NSDictionary<NSString*, NSString*>* filterParameters = nil;
    if (isFilterPrimitive) {
        BOOL variableParameters = variableAttributeCount != 0 || resolvedVariables;
        filterParameters = reuseFilterAttributes && !variableParameters ? raw->filterParameters : IJSVGFilterParametersFromAttributes(attributeValues, builtInType != IJSVGNodeTypeNotFound ? IJSVGNodeClassForType(builtInType) : node.class);
    }
    __attribute__((cleanup(IJSVGReleaseGeometryLengths))) IJSVGNodeParsingContext context = { .deferredAttributes = deferredAttributes, .textAttributes = textAttributes, .reference = reference, .cachedGeometry = raw != nil && raw->cachesGeometry ? &raw->geometryCache : NULL, .parser = self, .element = element, .values = attributeValues, .style = styleSheet, .inlineStyle = nodeStyle, .attributePathData = attributePathData, .filterParameters = filterParameters };

    // Gradient href templates supply geometry and stops, not the directly
    // color interpolation presentation property of the referenced gradient.
    __attribute__((objc_precise_lifetime)) IJSVGStyleSheetStyle* ownInterpolationStyle = nil;
    __attribute__((objc_precise_lifetime)) NSString* ownInterpolationValue = nil;
    if (input.hasReference && (node.nodeTraits & IJSVGNodeTypeTraitGradient) != 0) {
        IJSVGBitFlags* interpolationAttribute = [[IJSVGBitFlags alloc] initWithLength:kIJSVGNodeAttributeStorageLength];
        [interpolationAttribute setBit:IJSVGNodeAttributeColorInterpolation];
        NSString* ownStyle = IJSVGXMLAttributeValue(IJSVGXMLAttributeForIdentifier(element, IJSVGNodeAttributeStyle));
        ownInterpolationStyle = ownStyle == nil ? nil : [[self parsedInlineStyleForValue:ownStyle] styleByResolvingVariables:customProperties];
        attributeValues[IJSVGNodeAttributeColorInterpolation] = IJSVGXMLAttributeValue(IJSVGXMLAttributeForIdentifier(element, IJSVGNodeAttributeColorInterpolation));
        IJSVGStoreCascadedStyleAttributes(styleSheet, ownInterpolationStyle, interpolationAttribute, attributeValues);
        ownInterpolationValue = attributeValues[IJSVGNodeAttributeColorInterpolation];
        if (IJSVGCSSValueMayContainVariables(ownInterpolationValue)) {
            ownInterpolationValue = IJSVGCSSResolveVariables(ownInterpolationValue, customProperties);
            attributeValues[IJSVGNodeAttributeColorInterpolation] = ownInterpolationValue;
        }
    }
    [node consumeAttributes:&context];
    if ((attributeValues[IJSVGNodeAttributeColorInterpolation] != nil || attributeValues[IJSVGNodeAttributeShapeRendering] != nil || attributeValues[IJSVGNodeAttributeImageRendering] != nil) && (node.nodeTraits & IJSVGNodeTypeTraitGraphics) != 0) {
        IJSVGGraphicsNode* graphics = (IJSVGGraphicsNode*)node;
        graphics.colorInterpolation = IJSVGPaintColorInterpolationForString(attributeValues[IJSVGNodeAttributeColorInterpolation]);
        graphics.shapeRendering = IJSVGShapeRenderingForString(attributeValues[IJSVGNodeAttributeShapeRendering]);
        graphics.imageRendering = IJSVGImageRenderingForString(attributeValues[IJSVGNodeAttributeImageRendering]);
    }
    IJSVGPublishGeometryLengths(&context);
    if (isFilterPrimitive && cacheFilterAttributes) {
        raw->filterParameters = ((IJSVGFilterPrimitive*)node).parameters;
    }
}

- (void)resolveTextPathForNode:(IJSVGTextPath*)node element:(IJSVGXMLNode*)element
{
    NSString* identifier = node.reference.fragmentIdentifier;
    if (identifier != nil) {
        IJSVGXMLNode* definition = [self detachedElementWithIdentifier:identifier];

        // Only geometry is valid here, do not recurse through arbitrary references.
        IJSVGNodeType type = IJSVGXMLType(definition);
        if ([IJSVGNode typeIsPathable:type]) {
            node.textPath = (IJSVGPath*)[self computeDetachedNodeWithIdentifier:identifier referencingNode:nil element:element];
            NSString* length = IJSVGXMLAttributeValue(IJSVGXMLAttributeForIdentifier(definition, IJSVGNodeAttributePathLength));
            if (length.length != 0) {
                NSMutableDictionary<NSString*, IJSVGTextAttributeValue*>* positioning = [node.positioning mutableCopy];
                positioning[IJSVGAttributePathLength] = IJSVGParseTextAttribute(length, IJSVGNodeAttributePathLength);
                node.positioning = positioning;
            }
        }
    }
    IJSVGTextAttributeValue* path = node.positioning[IJSVGAttributePath];
    if (path != nil) {
        IJSVGPath* geometry = [[IJSVGPath alloc] init];
        IJSVGMarkBuiltInNode(geometry, IJSVGNodeTypePath);
        [self applyPathData:path.string toNode:geometry];
        node.textPath = geometry;
    }
}

- (IJSVGText*)parseTextElement:(IJSVGXMLNode*)element type:(IJSVGNodeType)type parentNode:(IJSVGGraphicsNode*)parentNode
{
    Class nodeClass = type == IJSVGNodeTypeAnchor ? IJSVGTextAnchor.class : IJSVGNodeClassForType(type);
    IJSVGText* node = [[nodeClass alloc] init];
    node.type = type;
    IJSVGPreserveElementName(node, element);
    node.isTextPath = type == IJSVGNodeTypeTextPath;
    if ((parentNode.nodeTraits & IJSVGNodeTypeTraitGroup) != 0) {
        [(IJSVGGroup*)parentNode addChild:node];
    }
    IJSVGNodeDeferredAttributes deferredAttributes = { 0 };
    [self computeAttributesFromElement:element onNode:node ignoredAttributes:nil deferredAttributes:&deferredAttributes];

    // These are text positions, not a group translation.
    node.x = nil;
    node.y = nil;
    IJSVGXMLNode* children = IJSVGXMLFirstChild(element);
    NSMutableArray<IJSVGTextContent*>* content = [[NSMutableArray alloc] initWithCapacity:IJSVGXMLChildCount(element)];
    for (IJSVGXMLNode* child = children; child != NULL; child = IJSVGXMLNext(child)) {
        if (IJSVGXMLKind(child) == IJSVGXMLNodeKindText) {
            [content addObject:[[IJSVGTextContent alloc] initWithString:IJSVGXMLText(child) ?: @""]];
        } else {
            IJSVGNodeType childType = IJSVGXMLType(child);
            if (childType == IJSVGNodeTypeTextSpan || childType == IJSVGNodeTypeTextPath || childType == IJSVGNodeTypeAnchor) {
                IJSVGText* span = [self parseTextElement:(IJSVGXMLNode*)child type:childType parentNode:node];
                [content addObject:[[IJSVGTextContent alloc] initWithSpan:span]];
            }
        }
    }
    node.textContent = content;
    if (node.isTextPath) {
        [self resolveTextPathForNode:(IJSVGTextPath*)node element:element];
    }
    IJSVGApplyDeferredAttributes(&deferredAttributes, node, self, element);
    [node postProcess];
    return node;
}

- (IJSVGMarker*)markerForValue:(NSString*)value referencingNode:(IJSVGGraphicsNode*)node element:(IJSVGXMLNode*)element
{
    NSArray<NSString*>* identifiers = [IJSVGUtils defURLs:value];
    NSString* identifier = identifiers.count == 1 ? identifiers.firstObject : nil;
    IJSVGNode* definition = identifier == nil ? nil : [self computeDetachedNodeWithIdentifier:identifier referencingNode:node element:element];

    // An empty marker overrides inheritance for none and invalid references.
    return (definition.nodeTraits & IJSVGNodeTypeTraitMarker) != 0 ? (IJSVGMarker*)definition : [[IJSVGMarker alloc] init];
}

- (void)applyMarkerStart:(NSString*)start mid:(NSString*)mid end:(NSString*)end toNode:(IJSVGGraphicsNode*)node element:(IJSVGXMLNode*)element
{
    if (start != nil && ![start isEqualToString:IJSVGStringInherit]) {
        node.markerStart = [self markerForValue:start referencingNode:node element:element];
    }
    if (mid != nil && ![mid isEqualToString:IJSVGStringInherit]) {
        node.markerMid = [self markerForValue:mid referencingNode:node element:element];
    }
    if (end != nil && ![end isEqualToString:IJSVGStringInherit]) {
        node.markerEnd = [self markerForValue:end referencingNode:node element:element];
    }
}

- (NSArray<IJSVGTransform*>*)parsedTransformsForValue:(NSString*)value allowCSSUnits:(BOOL)allowCSSUnits
{
    NSMutableDictionary<NSString*, NSArray<IJSVGTransform*>*>* cache = allowCSSUnits ? _parsedCSSTransforms : _parsedSVGTransforms;
    NSArray<IJSVGTransform*>* transforms = cache[value];
    if (transforms != nil) {
        return [[NSArray alloc] initWithArray:transforms copyItems:YES];
    }
    transforms = [IJSVGTransform transformsForString:value allowCSSUnits:allowCSSUnits];
    if (value.length <= 1024 && cache.count < 128) {
        if (cache == nil) {
            cache = [[NSMutableDictionary alloc] init];
            if (allowCSSUnits) {
                _parsedCSSTransforms = cache;
            } else {
                _parsedSVGTransforms = cache;
            }
        }
        cache[value] = [[NSArray alloc] initWithArray:transforms copyItems:YES];
    }
    return transforms;
}

- (CGColorRef)parsedStopColorForAttribute:(IJSVGXMLAttribute*)attribute
{
    uint32_t rgba = 0;
    if (!IJSVGParseHexColorBytes(IJSVGXMLAttributeBytes(attribute), attribute->value.length, &rgba)) {
        return [self parsedStopColorForValue:IJSVGXMLAttributeValue(attribute)];
    }
    IJSVGHexColorEntry* entry = IJSVGHexColorSlot(&_hexColors, rgba);
    CGColorRef color = entry != NULL ? entry->color : NULL;
    if (color == NULL) {
        color = [IJSVGColor colorFromHEXInteger:rgba containsAlphaComponent:YES];
        if (color != NULL && _hexColors.count < IJSVGHexColorCacheLimit) {
            if (_hexColors.entries == NULL) {
                _hexColors.entries = calloc(IJSVGHexColorCacheCapacity, sizeof(*_hexColors.entries));
                entry = IJSVGHexColorSlot(&_hexColors, rgba);
            }
            if (entry != NULL) {
                entry->rgba = rgba;
                entry->color = CGColorRetain(color);
                _hexColors.count++;
            }
        }
    }
    return color;
}

- (CGColorRef)parsedStopColorForValue:(NSString*)value
{
    if (value.length == 0 || [value characterAtIndex:0] != '#') {
        return [IJSVGColor colorFromString:value];
    }
    CGColorRef color = (__bridge CGColorRef)_parsedColors[value];
    if (color == nil) {
        color = [IJSVGColor colorFromString:value];
        if (color != nil && _parsedColors.count < 256) {
            if (_parsedColors == nil) {
                _parsedColors = [[NSMutableDictionary alloc] init];
            }
            _parsedColors[value] = (__bridge id)color;
        }
    }
    return color;
}

- (IJSVGColorNode*)colorPaintForValue:(NSString*)value
{
    CGColorRef color = CGColorRetain((__bridge CGColorRef)_parsedColors[value]);
    if (color == NULL) {
        color = [IJSVGColor newCGColorFromString:value];

        // Plots and exported artwork often use several hundred distinct colors.
        // Keep enough entries that later uses of each one are still cached.
        if (color != NULL && value.length <= 1024 && _parsedColors.count < 2048) {
            if (_parsedColors == nil) {
                _parsedColors = [[NSMutableDictionary alloc] init];
            }
            _parsedColors[value] = (__bridge id)color;
        }
    }
    IJSVGColorNode* colorNode = [[IJSVGColorNode alloc] initWithColor:color];
    IJSVGMarkBuiltInNode(colorNode, IJSVGBuiltInColorNodeType);
    colorNode.usesCurrentColor = [value caseInsensitiveCompare:IJSVGColorCurrentColorName] == NSOrderedSame;
    colorNode.contextPaint = IJSVGContextPaintFromString(value);
    if (colorNode.contextPaint != IJSVGContextPaintNone) {
        // A context paint outside an instantiated marker paints nothing.
        colorNode.isNoneOrTransparent = YES;
    } else if (color == NULL) {
        colorNode.isNoneOrTransparent = [IJSVGColor isNoneOrTransparent:value];
    }
    CGColorRelease(color);
    return colorNode;
}

- (IJSVGMarker*)parseMarkerElement:(IJSVGXMLNode*)element deferredAttributes:(IJSVGNodeDeferredAttributes*)deferredAttributes
{
    // Definitions are instantiated only through a marker reference.
    NSString* identifier = IJSVGParserElementIdentifier(element);
    if (identifier == nil || ![self.activeReferences containsObject:identifier]) {
        return nil;
    }
    IJSVGMarker* marker = [[IJSVGMarker alloc] init];
    IJSVGMarkBuiltInNode(marker, IJSVGNodeTypeMarker);
    IJSVGPreserveElementName(marker, element);
    marker.styleParent = [self styleAncestorForElement:IJSVGXMLParent(element)];
    [self computeAttributesFromElement:element onNode:marker ignoredAttributes:nil deferredAttributes:deferredAttributes];
    [self computeElement:element parentNode:marker];
    return marker;
}

// Stops reference expansion and child construction after cancellation.
- (IJSVGNode*)parseElement:(IJSVGXMLNode*)element parentNode:(IJSVGGraphicsNode*)node
{
    if (IJSVGCancellationIsCancelled(_cancellation)) {
        return nil;
    }
    IJSVGNodeType nodeType = IJSVGXMLType(element);
    if (nodeType == IJSVGNodeTypeNotFound) {
        return nil;
    }

    [self parseDefElement:element parentNode:node recursive:NO];
    if (IJSVGCancellationIsCancelled(_cancellation)) {
        return nil;
    }

    IJSVGNodeDeferredAttributes deferredAttributes = { 0 };
    IJSVGNode* computedNode = nil;
    switch (nodeType) {
        case IJSVGNodeTypeText:
            return [self parseTextElement:element type:nodeType parentNode:node];
        case IJSVGNodeTypeSymbol:

            // Symbols are instantiated only as the direct target of a use.
            break;
        case IJSVGNodeTypeTextPath:
        case IJSVGNodeTypeTextSpan:

            // A standalone tspan is not rendered.
            break;
        case IJSVGNodeTypeMarker: {
            computedNode = [self parseMarkerElement:element deferredAttributes:&deferredAttributes];
            break;
        }
        case IJSVGNodeTypeForeignObject: {
            // do nothing for foreign objects, we dont support them
            break;
        }

        case IJSVGNodeTypeStyle: {
            [self parseStyleElement:element parentNode:node];
            break;
        }

        // we can treat unkown element as groups, as some people
        // thought it was a good idea to stick HTML within the markup
        case IJSVGNodeTypeFont:
        case IJSVGNodeTypeGlyph:
        case IJSVGNodeTypeUnknown:
        case IJSVGNodeTypeSwitch:
        case IJSVGNodeTypeAnchor:
        case IJSVGNodeTypeGroup: {
            computedNode = [self parseGroupElement:element parentNode:node nodeType:nodeType deferredAttributes:&deferredAttributes];
            break;
        }
        case IJSVGNodeTypeSVG: {
            computedNode = [self parseSVGElement:element parentNode:node deferredAttributes:&deferredAttributes];
            break;
        }
        case IJSVGNodeTypePath: {
            computedNode = [self parsePathElement:element parentNode:node deferredAttributes:&deferredAttributes];
            break;
        }
        case IJSVGNodeTypeCircle: {
            computedNode = [self parseCircleElement:element parentNode:node deferredAttributes:&deferredAttributes];
            break;
        }
        case IJSVGNodeTypeEllipse: {
            computedNode = [self parseEllipseElement:element parentNode:node deferredAttributes:&deferredAttributes];
            break;
        }
        case IJSVGNodeTypeRect: {
            computedNode = [self parseRectElement:element parentNode:node deferredAttributes:&deferredAttributes];
            break;
        }
        case IJSVGNodeTypePolygon: {
            computedNode = [self parsePolygonElement:element parentNode:node deferredAttributes:&deferredAttributes];
            break;
        }
        case IJSVGNodeTypePolyline: {
            computedNode = [self parsePolyLineElement:element parentNode:node deferredAttributes:&deferredAttributes];
            break;
        }
        case IJSVGNodeTypeLine: {
            computedNode = [self parseLineElement:element parentNode:node deferredAttributes:&deferredAttributes];
            break;
        }
        case IJSVGNodeTypeImage: {
            computedNode = [self parseImageElement:element parentNode:node deferredAttributes:&deferredAttributes];
            break;
        }
        case IJSVGNodeTypePattern: {
            computedNode = [self parsePatternElement:element parentNode:node deferredAttributes:&deferredAttributes];
            break;
        }
        case IJSVGNodeTypeClipPath: {
            computedNode = [self parseClipPathElement:element parentNode:node deferredAttributes:&deferredAttributes];
            break;
        }
        case IJSVGNodeTypeFilter: {
            computedNode = [self parseFilterElement:element parentNode:node deferredAttributes:&deferredAttributes];
            break;
        }
        case IJSVGNodeTypeMask: {
            computedNode = [self parseMaskElement:element parentNode:node deferredAttributes:&deferredAttributes];
            break;
        }
        case IJSVGNodeTypeUse: {
            computedNode = [self parseUseElement:element parentNode:node deferredAttributes:&deferredAttributes];
            break;
        }
        case IJSVGNodeTypeLinearGradient: {
            computedNode = [self parseLinearGradientElement:element parentNode:node deferredAttributes:&deferredAttributes];
            break;
        }
        case IJSVGNodeTypeRadialGradient: {
            computedNode = [self parseRadialGradientElement:element parentNode:node deferredAttributes:&deferredAttributes];
            break;
        }
        case IJSVGNodeTypeStop: {
            computedNode = [self parseStopElement:element parentNode:node deferredAttributes:&deferredAttributes];
            break;
        }
        case IJSVGNodeTypeTitle: {
            [self parseTitleElement:element parentNode:node deferredAttributes:&deferredAttributes];
            break;
        }
        case IJSVGNodeTypeDesc: {
            [self parseDescElement:element parentNode:node deferredAttributes:&deferredAttributes];
            break;
        }
        case IJSVGNodeTypeDef: {
            // defs have already been handled by the parseDefElement
            // call further up
            break;
        }
        default:
            break;
    }

    if (IJSVGCancellationIsCancelled(_cancellation)) {
        return nil;
    }

    // some nodes require post processing once their tree has been worked out
    IJSVGApplyDeferredAttributes(&deferredAttributes, computedNode, self, element);

    if (IJSVGCancellationIsCancelled(_cancellation)) {
        return nil;
    }

    // perform any post processing
    [computedNode postProcess];

    return computedNode;
}

// Builds children until complete or cancelled.
- (void)computeElement:(IJSVGXMLNode*)element parentNode:(IJSVGGraphicsNode*)node
{
    if (IJSVGXMLChildCount(element) == 0) {
        return;
    }
    [self computeDefsForElement:element parentNode:node];
    BOOL isSwitch = (node.nodeTraits & IJSVGNodeTypeTraitSwitch) != 0;
    IJSVGXMLNode* selectedChild = isSwitch ? [IJSVGSwitch selectedChildInXML:element preferredLanguages:NSLocale.preferredLanguages] : nil;
    for (IJSVGXMLNode* childNode = IJSVGXMLFirstChild(element); childNode != NULL; childNode = IJSVGXMLNext(childNode)) {
        if (IJSVGCancellationIsCancelled(_cancellation)) {
            break;
        }
        if (IJSVGXMLKind(childNode) != IJSVGXMLNodeKindElement) {
            continue;
        }
        IJSVGXMLNode* child = (IJSVGXMLNode*)childNode;
        if (isSwitch && child != selectedChild && IJSVGXMLType(child) != IJSVGNodeTypeStyle) {
            continue;
        }
        [self parseElement:child parentNode:node];
    }
}

#pragma mark Detaching nodes

- (void)detachElement:(IJSVGXMLNode*)element withIdentifier:(NSString*)identifier
{
    // we can just store the reference for later, we used to copy at this point
    // but realised there can be a lot of elements with IDs that dont actually
    // ever get used, so just store reference and let the usage deal with copy and
    // detach
    if (_detachedReferences != NULL && identifier != nil && element != NULL) {
        CFDictionarySetValue(_detachedReferences, (__bridge CFStringRef)identifier, element);
    }
}

- (IJSVGXMLNode*)detachedElementWithIdentifier:(NSString*)identifier
{
    return _detachedReferences == NULL || identifier == nil ? NULL : (IJSVGXMLNode*)CFDictionaryGetValue(_detachedReferences, (__bridge CFStringRef)identifier);
}

// Prepares selector relationships without finishing cancelled traversals.
- (void)configureSelectorChildrenForElement:(IJSVGXMLNode*)element parent:(IJSVGStyleSheetSelectorRecord*)parent nodes:(CFMutableDictionaryRef)nodes
{
    parent.selectorHasContent = element->hasSelectorText;
    if (IJSVGXMLFirstChild(element) == NULL) {
        return;
    }
    NSUInteger capacity = 8;
    while (capacity < (NSUInteger)element->childCount * 2) {
        capacity *= 2;
    }
    IJSVGSelectorTypeCount* typeCounts = calloc(capacity, sizeof(*typeCounts));
    NSUInteger childCount = 0;
    IJSVGStyleSheetSelectorRecord* previous = nil;
    for (IJSVGXMLNode* child = IJSVGXMLFirstChild(element); child != NULL; child = IJSVGXMLNext(child)) {
        if (IJSVGCancellationIsCancelled(_cancellation)) {
            break;
        }
        if (child->kind == IJSVGXMLNodeKindText || child->kind == IJSVGXMLNodeKindCDATA) {
            // Selectors 3/browser :empty semantics: even whitespace text counts.
            parent.selectorHasContent |= child->text.length != 0;
        }
        if (IJSVGXMLKind(child) != IJSVGXMLNodeKindElement) {
            continue;
        }
        parent.selectorHasContent = YES;
        IJSVGStyleSheetSelectorRecord* record = [self buildSelectorTreeForElement:child nodes:nodes];
        record.selectorParent = parent;
        record.selectorPreviousSibling = previous;
        previous.selectorNextSibling = record;
        if (previous == nil) {
            parent.selectorFirstChild = record;
        }
        previous = record;
        record.childIndex = ++childCount;
        if (typeCounts != NULL) {
            record.typeIndex = ++IJSVGSelectorTypeSlot(typeCounts, capacity, child)->count;
        }
    }
    if (IJSVGCancellationIsCancelled(_cancellation)) {
        free(typeCounts);
        return;
    }
    for (IJSVGStyleSheetSelectorRecord* record = parent.selectorFirstChild; record != nil; record = record.selectorNextSibling) {
        record.childCount = childCount;
        if (typeCounts != NULL) {
            record.typeCount = IJSVGSelectorTypeSlot(typeCounts, capacity, record.selectorElement)->count;
        } else {
            // Allocation failure preserves selector semantics without a cache.
            NSUInteger count = 0;
            for (IJSVGStyleSheetSelectorRecord* sibling = parent.selectorFirstChild; sibling != nil; sibling = sibling.selectorNextSibling) {
                count += IJSVGSelectorElementsHaveSameType(record.selectorElement, sibling.selectorElement);
                if (sibling == record) {
                    record.typeIndex = count;
                }
            }
            record.typeCount = count;
        }
    }
    free(typeCounts);
}

- (IJSVGStyleSheetSelectorRecord*)buildSelectorTreeForElement:(IJSVGXMLNode*)element nodes:(CFMutableDictionaryRef)nodes
{
    IJSVGStyleSheetSelectorRecord* node = [[IJSVGStyleSheetSelectorRecord alloc] init];
    node.name = IJSVGXMLLocalName(element);
    node.selectorElement = element;
    node.namespaceURI = element->uri != NULL ? [NSString stringWithUTF8String:element->uri] : nil;
    node.identifier = IJSVGParserElementIdentifier(element);
    NSString* className = IJSVGXMLAttributeValue(IJSVGXMLAttributeForIdentifier(element, IJSVGNodeAttributeClass));
    if (className.length != 0) {
        node.classNameList = IJSVGClassNameList(className);
    }
    CFDictionarySetValue(nodes, element, (__bridge CFTypeRef)node);
    [self configureSelectorChildrenForElement:element parent:node nodes:nodes];
    return node;
}

- (IJSVGStyleSheetSelectorRecord*)selectorNodeForElement:(IJSVGXMLNode*)element
{
    if (!_styleSheet.requiresSelectorTree) {
        return nil;
    }
    IJSVGStyleSheetSelectorRecord* scoped = (__bridge IJSVGStyleSheetSelectorRecord*)IJSVGParserSelectorValue(_selectorScope, element);
    if (scoped != nil) {
        return scoped;
    }
    if (_selectorNodes == NULL) {
        _selectorNodes = IJSVGParserSelectorTableCreate();
        [self buildSelectorTreeForElement:IJSVGXMLRoot(_document) nodes:_selectorNodes];
    }
    return (__bridge IJSVGStyleSheetSelectorRecord*)IJSVGParserSelectorValue(_selectorNodes, element);
}

- (IJSVGGraphicsNode*)styleAncestorForElement:(IJSVGXMLNode*)element
{
    if (IJSVGXMLKind(element) != IJSVGXMLNodeKindElement) {
        return nil;
    }
    IJSVGXMLNode* source = (IJSVGXMLNode*)element;
    IJSVGGraphicsNode* ancestor = [self.styleAncestors objectForKey:IJSVGXMLKey(source)];
    if (ancestor != nil) {
        return ancestor;
    }
    ancestor = [[IJSVGGroup alloc] init];
    IJSVGMarkBuiltInNode(ancestor, IJSVGNodeTypeGroup);
    IJSVGPreserveElementName(ancestor, source);
    [self.styleAncestors setObject:ancestor forKey:IJSVGXMLKey(source)];
    ancestor.styleParent = [self styleAncestorForElement:IJSVGXMLParent(source)];

    // Reuse normal attribute parsing without rendering ancestor effects.
    IJSVGNodeDeferredAttributes deferredAttributes = { 0 };
    [self computeAttributesFromElement:source onNode:ancestor ignoredAttributes:nil deferredAttributes:&deferredAttributes];
    return ancestor;
}

- (void)applyPaintValue:(NSString*)value node:(IJSVGGraphicsNode*)node element:(IJSVGXMLNode*)element stroke:(BOOL)stroke
{
    NSString* identifier = [IJSVGUtils defURL:value];
    if (identifier == nil) {
        IJSVGColorNode* color = [self colorPaintForValue:value];
        if (stroke) {
            node.stroke = color;
        } else {
            node.fill = color;
        }
        return;
    }

    // An unresolved server paints nothing unless an explicit fallback is supplied.
    // Keep this distinct from nil, which means inherited paint on graphics nodes.
    IJSVGColorNode* fallback = nil;

    // The common unquoted fragment form was already validated by defURL:.
    // Its exact length rules out a fallback without encoding the strings again.
    BOOL simpleReference = value.length == identifier.length + 6 && [value hasPrefix:@"url(#"] && [value hasSuffix:@")"];
    if (!simpleReference) {
        const char* bytes = value.UTF8String;
        NSUInteger length = strlen(bytes);
        IJSVGCSSComponents components;
        BOOL valid = IJSVGCSSComponentsCreateWithOptions(bytes, length, IJSVGCSSParserOptionLeadingURL, &components);
        if (valid && components.count != 0) {
            NSUInteger next = components.values[0].next;
            if (next < components.count) {
                const IJSVGCSSComponent* token = components.values + next;
                NSString* fallbackValue = [[NSString alloc] initWithBytes:bytes + token->offset length:token->length encoding:NSUTF8StringEncoding];
                fallback = [self colorPaintForValue:fallbackValue];
                valid = token->next == components.count && fallback.contextPaint == IJSVGContextPaintNone
                    && (fallback.color != NULL || fallback.usesCurrentColor || fallback.isNoneOrTransparent);
            }
        }
        IJSVGCSSComponentsRelease(&components);
        if (!valid) {
            return;
        }
    }

    void (^apply)(IJSVGNode*) = ^(IJSVGNode* paint) {
        // References to elements other than paint servers are also invalid.
        IJSVGNode* resolved = (paint.nodeTraits & IJSVGNodeTypeTraitGradient) != 0 || (paint.nodeTraits & IJSVGNodeTypeTraitPattern) != 0 ? paint : fallback;
        if (resolved == nil) {
            IJSVGColorNode* empty = [[IJSVGColorNode alloc] initWithColor:NULL];
            empty.isNoneOrTransparent = YES;
            resolved = empty;
        }
        if (stroke) {
            node.stroke = resolved;
        } else {
            node.fill = resolved;
        }
    };
    if ([self.styleAncestors objectForKey:IJSVGXMLKey(element)] == node && [self.activeReferences containsObject:identifier]) {
        NSMutableArray<void (^)(IJSVGNode*)>* pending = self.pendingStylePaints[identifier];
        if (pending == nil) {
            pending = [[NSMutableArray alloc] init];
            self.pendingStylePaints[identifier] = pending;
        }
        [pending addObject:apply];
        return;
    }
    IJSVGNodeType type = IJSVGXMLType([self detachedElementWithIdentifier:identifier]);
    if (type != IJSVGNodeTypeLinearGradient && type != IJSVGNodeTypeRadialGradient && type != IJSVGNodeTypePattern) {
        apply(nil);
        return;
    }
    apply([self computeDetachedNodeWithIdentifier:identifier referencingNode:node element:element]);
}

/// Copies the attribute derived state of a plain primitive for another element.
- (IJSVGFilterPrimitive*)plainPrimitiveFromTemplate:(IJSVGFilterPrimitive*)source element:(IJSVGXMLNode*)element
{
    IJSVGFilterPrimitive* primitive = [[IJSVGNodeClassForType(source.type) alloc] initWithParameterStateFromPrimitive:source];
    IJSVGMarkBuiltInNode(primitive, source.type);
    primitive.type = source.type;
    IJSVGPreserveElementName(primitive, element);
    primitive.input = source.input;
    primitive.input2 = source.input2;
    primitive.result = source.result;

    // Match the definition parent assigned by the general attribute path.
    IJSVGGraphicsNode* definitionParent = IJSVGDefinitionParentForElement(_definitionStyleParent, element);
    if (definitionParent != nil) {
        primitive.styleParent = definitionParent;
    }
    return primitive;
}

// Cache only context independent composite definitions. Geometry, styles,
// references and child IDs stay on the normal cascade path.
- (IJSVGFilter*)plainFilterFromTemplate:(IJSVGFilter*)source
{
    // Eligibility permits only the ID and literal composite parameters. Avoid
    // the general node copy, which resolves unrelated inherited paint styles.
    IJSVGFilter* filter = [[IJSVGFilter alloc] init];
    IJSVGMarkBuiltInNode(filter, IJSVGNodeTypeFilter);
    filter.identifier = source.identifier;
    filter.name = source.name;
    filter.styleParent = source.styleParent;

    // Eligible templates hold exactly one primitive child, so reading it
    // directly avoids building a filtered primitives array for every copy.
    IJSVGFilterPrimitive* original = (IJSVGFilterPrimitive*)source.children.firstObject;
    IJSVGFilterPrimitive* primitive = [[IJSVGNodeClassForType(original.type) alloc] initWithParameterStateFromPrimitive:original];
    IJSVGMarkBuiltInNode(primitive, original.type);
    primitive.name = original.name;
    primitive.input = original.input;
    primitive.input2 = original.input2;
    [filter addChild:primitive];
    return filter;
}

- (BOOL)canCachePlainFilterElement:(IJSVGXMLNode*)element prototype:(IJSVGFilter* __autoreleasing*)prototype
{
    *prototype = nil;
    if (IJSVGXMLType(element) != IJSVGNodeTypeFilter || element->childCount != 1) {
        return NO;
    }
    NSUInteger rules = _styleSheet.ruleCount;
    if (!_plainFilterStylesKnown || rules != _plainFilterStyleRuleCount) {
        IJSVGByteCacheDestroy(_plainFilterTemplates);
        _plainFilterTemplates = NULL;
        _hasPlainFilterStyles = [_styleSheet mayAffectAttributes:[self allowedAttributesForNodeClass:IJSVGFilter.class]]
            || [_styleSheet mayAffectAttributes:[self allowedAttributesForNodeClass:IJSVGNodeClassForType(IJSVGNodeTypeFilterComposite)]];
        _plainFilterStyleRuleCount = rules;
        _plainFilterStylesKnown = YES;
    }
    if (_hasPlainFilterStyles) {
        return NO;
    }

    // XML is immutable for this parse. A cached template has already passed
    // these structural checks. Refresh stylesheet eligibility before reuse.
    *prototype = (__bridge IJSVGFilter*)IJSVGByteCacheGetValue(_plainFilterTemplates, &element, sizeof(element));
    if (*prototype != nil) {
        return YES;
    }
    IJSVGXMLAttributeList attributes = IJSVGXMLAttributes(element);
    for (NSUInteger index = 0; index < attributes.count; index++) {
        if (attributes.first[index].identifier != IJSVGNodeAttributeID) {
            return NO;
        }
    }
    IJSVGXMLNode* child = IJSVGXMLFirstChild(element);
    if (IJSVGXMLType(child) != IJSVGNodeTypeFilterComposite || child->childCount != 0) {
        return NO;
    }
    attributes = IJSVGXMLAttributes(child);
    for (NSUInteger index = 0; index < attributes.count; index++) {
        IJSVGXMLAttribute* attribute = attributes.first + index;
        NSString* value = IJSVGXMLAttributeValue(attribute);
        switch (attribute->identifier) {
            case IJSVGNodeAttributeIn:
            case IJSVGNodeAttributeIn2:
                if (![value isEqualToString:@"SourceGraphic"] && ![value isEqualToString:@"SourceAlpha"] && ![value isEqualToString:@"BackgroundImage"] && ![value isEqualToString:@"BackgroundAlpha"]) {
                    return NO;
                }
                break;
            case IJSVGNodeAttributeOperator:
                if (![value isEqualToString:@"arithmetic"]) {
                    return NO;
                }
                break;
            case IJSVGNodeAttributeK1:
            case IJSVGNodeAttributeK2:
            case IJSVGNodeAttributeK3:
            case IJSVGNodeAttributeK4:

                // Literal constants also exclude CSS keywords and variables.
                if (![value isEqualToString:@"0"] && ![value isEqualToString:@"1"]) {
                    return NO;
                }
                break;
            default:
                return NO;
        }
    }
    return YES;
}

- (IJSVGNode*)computeDetachedNodeWithIdentifier:(NSString*)identifier referencingNode:(IJSVGGraphicsNode*)node element:(IJSVGXMLNode*)element
{
    IJSVGXMLNode* source = [self detachedElementWithIdentifier:identifier];
    if (source == nil || [self.activeReferences containsObject:identifier]) {
        return nil;
    }
    if ([self isElement:element decedentOf:source]) {
        [self recursionDetectedOn:element decendentOf:source identifier:identifier];
        return nil;
    }
    IJSVGFilter* prototype = nil;
    BOOL cacheable = [self canCachePlainFilterElement:source prototype:&prototype];
    if (prototype != nil) {
        return [self plainFilterFromTemplate:prototype];
    }
    [self.activeReferences addObject:identifier];
    CFDictionaryRef previousScope = _selectorScope;
    _selectorScope = NULL;
    IJSVGDefinitionStyleParent context = { .element = source, .previous = _definitionStyleParent };
    @try {
        __attribute__((objc_precise_lifetime)) IJSVGGraphicsNode* parent = [self styleAncestorForElement:IJSVGXMLParent(source)];
        context.parent = parent;
        _definitionStyleParent = &context;
        IJSVGNode* detached = [self parseElement:source parentNode:node].detach;
        detached.styleParent = parent;
        if (cacheable && IJSVGByteCacheGetCount(_plainFilterTemplates) < 128) {
            if (_plainFilterTemplates == NULL) {
                _plainFilterTemplates = IJSVGByteCacheCreate(128, 16 * 1024);
            }
            IJSVGFilter* snapshot = [self plainFilterFromTemplate:(IJSVGFilter*)detached];
            IJSVGByteCacheSetValue(_plainFilterTemplates, &source, sizeof(source), (__bridge CFTypeRef)snapshot);
        }
        for (void (^apply)(IJSVGNode*) in self.pendingStylePaints[identifier]) {
            apply(detached);
        }
        return detached;
    } @finally {
        [self.pendingStylePaints removeObjectForKey:identifier];
        _definitionStyleParent = context.previous;
        [self.activeReferences removeObject:identifier];
        _selectorScope = previousScope;
    }
}

- (void)recursionDetectedOn:(IJSVGXMLNode*)element decendentOf:(IJSVGXMLNode*)parent identifier:(NSString*)identifier
{
    // For now, we only want to log these for debug builds whilst we fix any
    // SVGs that are problematic.
#if DEBUG
    NSLog(@"<%@> Recursion detected in file: \"%@\", with identifer: \"%@\"", NSStringFromClass(self.class), _fileURL ?: @"Unknown", identifier);
#endif
}

- (BOOL)isElement:(IJSVGXMLNode*)element decedentOf:(IJSVGXMLNode*)parentElement
{
    IJSVGXMLNode* parent = (IJSVGXMLNode*)IJSVGXMLParent(element);
    while (parent != nil) {
        if (parentElement == parent) {
            return YES;
        }
        parent = (IJSVGXMLNode*)IJSVGXMLParent(parent);
    }
    return NO;
}

- (IJSVGInheritedElement*)inheritedElementForElement:(IJSVGXMLNode*)element visiting:(const IJSVGInheritedVisit*)visiting
{
    CFTypeRef* slot = NULL;
    if (element->document == _document) {
        if (_inheritedElements == NULL) {
            _inheritedElements = calloc(_document->nodeCount, sizeof(*_inheritedElements));
        }
        if (_inheritedElements != NULL) {
            slot = &_inheritedElements[element - _document->nodes];
        }
    }
    if (slot != NULL && *slot != NULL) {
        return *slot == kCFNull ? nil : (__bridge IJSVGInheritedElement*)*slot;
    }

    // A stack path preserves cycle detection if the cache cannot be allocated
    // or an ancestor belongs to another document.
    if (visiting != NULL && visiting->uncached) {
        for (const IJSVGInheritedVisit* parent = visiting; parent != NULL; parent = parent->parent) {
            if (parent->element == element) {
                return nil;
            }
        }
    }
    IJSVGInheritedVisit visit = { element, visiting, slot == NULL || (visiting != NULL && visiting->uncached) };
    if (slot != NULL) {
        *slot = CFRetain(kCFNull);
    }
    @try {
        NSString* identifier = [self referenceForElement:element].fragmentIdentifier;
        IJSVGXMLNode* source = identifier == nil ? NULL : [self detachedElementWithIdentifier:identifier];
        IJSVGInheritedElement* fallback = source == NULL ? nil : [self inheritedElementForElement:source visiting:&visit];
        IJSVGInheritedElement* input = [[IJSVGInheritedElement alloc] initWithElement:element fallback:fallback];
        if (slot != NULL) {
            IJSVGParserReplaceCacheValue(slot, (__bridge CFTypeRef)input);
        }
        return input;
    } @finally {
        if (slot != NULL && *slot == kCFNull) {
            CFRelease(*slot);
            *slot = NULL;
        }
    }
}

- (CFDictionaryRef)selectorScopeForInheritedElement:(IJSVGInheritedElement*)input
{
    if (!_styleSheet.requiresSelectorTree) {
        return NULL;
    }
    CFMutableDictionaryRef scope = (CFMutableDictionaryRef)IJSVGParserSelectorValue(_inheritedSelectorScopes, input.element);
    if (scope != NULL) {
        return scope;
    }
    if (_inheritedSelectorScopes == NULL) {
        _inheritedSelectorScopes = IJSVGParserSelectorTableCreate();
    }
    scope = IJSVGParserSelectorTableCreate();
    CFDictionarySetValue(_inheritedSelectorScopes, input.element, scope);
    CFRelease(scope);
    IJSVGStyleSheetSelectorRecord* root = [[IJSVGStyleSheetSelectorRecord alloc] init];
    root.name = IJSVGXMLLocalName(input.element);
    root.selectorElement = input.element;
    root.selectorAttributeOverlay = input.attributes.overlay;
    root.selectorAttributeCount = input.attributes.count;
    IJSVGXMLAttributeList inputAttributeIterator = input.attributes;
    for (IJSVGXMLAttribute* attribute = IJSVGXMLFirstAttribute(&inputAttributeIterator); attribute != NULL; attribute = IJSVGXMLNextAttribute(&inputAttributeIterator)) {
        if (attribute->identifier == IJSVGNodeAttributeID) {
            root.identifier = IJSVGXMLAttributeValue(attribute);
        } else if (attribute->identifier == IJSVGNodeAttributeClass) {
            root.classNameList = IJSVGClassNameList(IJSVGXMLAttributeValue(attribute));
        }
    }
    CFDictionarySetValue(scope, input.element, (__bridge CFTypeRef)root);
    root.namespaceURI = input.element->uri != NULL ? [NSString stringWithUTF8String:input.element->uri] : nil;
    [self configureSelectorChildrenForElement:input.childrenElement parent:root nodes:scope];
    return scope;
}

- (void)computeAttributesFromElement:(IJSVGXMLNode*)element onNode:(IJSVGNode*)node input:(IJSVGInheritedElement*)input deferredAttributes:(IJSVGNodeDeferredAttributes*)deferredAttributes
{
    IJSVGInheritedElement* previous = _attributeInput;
    _attributeInput = input;
    @try {
        [self computeAttributesFromElement:element onNode:node ignoredAttributes:nil deferredAttributes:deferredAttributes];
    } @finally {
        _attributeInput = previous;
    }
}

- (BOOL)hasGradientStopStyles
{
    NSUInteger count = _styleSheet.ruleCount;
    if (!_gradientStopStylesKnown || count != _gradientStopStyleRuleCount) {
        _hasGradientStopStyles = count != 0 && [_styleSheet mayAffectAttributes:[self allowedAttributesForNodeClass:IJSVGStop.class]];
        _gradientStopStyleRuleCount = count;
        _gradientStopStylesKnown = YES;
    }
    return _hasGradientStopStyles;
}

/// Reports whether any stylesheet rule can set an attribute of a linear
/// gradient. Unrelated rules, such as universal stroke styles, keep coordinate
/// only gradients on the plain path.
- (BOOL)hasLinearGradientStyles
{
    NSUInteger count = _styleSheet.ruleCount;
    if (!_linearGradientStylesKnown || count != _linearGradientStyleRuleCount) {
        _hasLinearGradientStyles = count != 0 && [_styleSheet mayAffectAttributes:[self allowedAttributesForNodeClass:IJSVGLinearGradient.class]];
        _linearGradientStyleRuleCount = count;
        _linearGradientStylesKnown = YES;
    }
    return _hasLinearGradientStyles;
}

- (void)populateGradient:(IJSVGGradient*)gradient fromElement:(IJSVGXMLNode*)element
{
    // Unrelated rules (for example the universal stroke rules from Matplotlib) do
    // not require a cascade for plain stops. Keep dependent values and all
    // rules that can affect a stop on the general path.
    BOOL plainStops = ![self hasGradientStopStyles];
    unsigned char stopKey[IJSVGGradientStopKeyCapacity];
    NSUInteger stopKeyLength = 0;
    BOOL canShareStops = plainStops && IJSVGGradientStopCacheKey(element, gradient.fillOpacity.value, stopKey, &stopKeyLength);
    IJSVGGradientStops* sharedStops = canShareStops ? (__bridge IJSVGGradientStops*)IJSVGByteCacheGetValue(_sharedGradientStops, stopKey, stopKeyLength) : nil;
    if (sharedStops != nil) {
        [sharedStops applyToGradient:gradient];
        return;
    }
    BOOL cacheable = plainStops && (_styleSheet.ruleCount == 0 || [IJSVGGradientStops canCacheElement:element]);
    IJSVGParserGradientEntry* entry = cacheable ? IJSVGParserGradientEntryForElement(&_gradientCache, _document, element) : NULL;
    IJSVGGradientStops* data = entry != NULL ? (__bridge IJSVGGradientStops*)entry->stops : nil;
    if (data != nil && data.inheritedOpacity == gradient.fillOpacity.value) {
        [data applyToGradient:gradient];
        return;
    }
    BOOL populatedPlain = plainStops && IJSVGPopulatePlainGradientStops(gradient, element, self);
    if (!populatedPlain) {
        [self computeElement:element parentNode:gradient];
    }
    [gradient parseColorStops];
    if (populatedPlain && canShareStops && IJSVGByteCacheGetCount(_sharedGradientStops) < 512 && ![self hasGradientStopStyles] && [IJSVGGradientStops canSharePlainElement:element parser:self]) {
        IJSVGGradientStops* snapshot = [[IJSVGGradientStops alloc] initWithGradient:gradient element:element parser:self];
        if (_sharedGradientStops == NULL) {
            _sharedGradientStops = IJSVGByteCacheCreate(512, 2 * 1024 * 1024);
        }
        IJSVGByteCacheSetValue(_sharedGradientStops, stopKey, stopKeyLength, (__bridge CFTypeRef)snapshot);
    }
    if (!cacheable || [self hasGradientStopStyles]) {
        return;
    }
    if (entry == NULL) {
        return;
    }
    if (entry->stopState == 0) {
        entry->stopState = 1;
    } else if (entry->stopState == 1) {
        if ([IJSVGGradientStops canCacheElement:element]) {
            data = [[IJSVGGradientStops alloc] initWithGradient:gradient element:element parser:self];
            IJSVGParserReplaceCacheValue(&entry->stops, (__bridge CFTypeRef)data);
        } else {
            entry->stopState = 2;
        }
    }
}

- (void)parseLinearGeometry:(IJSVGLinearGradient*)gradient element:(IJSVGXMLNode*)element attributes:(IJSVGXMLAttributeList)attributes
{
    IJSVGParserGradientEntry* entry = IJSVGParserGradientEntryForElement(&_gradientCache, _document, element);
    IJSVGGradientGeometry* data = entry != NULL ? entry->linearGeometry : NULL;
    if (data != NULL && data->units == gradient.units) {
        IJSVGGradientGeometryApplyLinear(data, gradient);
        return;
    }
    [IJSVGLinearGradient parseGeometryFromAttributes:attributes gradient:gradient];
    if (entry == NULL) {
        return;
    }
    if (entry->linearGeometrySeen) {
        IJSVGGradientGeometry* snapshot = IJSVGGradientGeometryCreateLinear(gradient);
        if (snapshot != NULL) {
            IJSVGGradientGeometryDestroy(entry->linearGeometry);
            entry->linearGeometry = snapshot;
        }
    } else {
        // A first use needs only a marker, not a snapshot allocation.
        entry->linearGeometrySeen = YES;
    }
}

- (void)parseRadialGeometry:(IJSVGRadialGradient*)gradient element:(IJSVGXMLNode*)element attributes:(IJSVGXMLAttributeList)attributes
{
    IJSVGParserGradientEntry* entry = IJSVGParserGradientEntryForElement(&_gradientCache, _document, element);
    IJSVGGradientGeometry* data = entry != NULL ? entry->radialGeometry : NULL;
    if (data != NULL && data->units == gradient.units) {
        IJSVGGradientGeometryApplyRadial(data, gradient);
        return;
    }
    [IJSVGRadialGradient parseGeometryFromAttributes:attributes gradient:gradient];
    if (entry == NULL) {
        return;
    }
    if (entry->radialGeometrySeen) {
        IJSVGGradientGeometry* snapshot = IJSVGGradientGeometryCreateRadial(gradient);
        if (snapshot != NULL) {
            IJSVGGradientGeometryDestroy(entry->radialGeometry);
            entry->radialGeometry = snapshot;
        }
    } else {
        // A first use needs only a marker, not a snapshot allocation.
        entry->radialGeometrySeen = YES;
    }
}

#pragma mark Node Types

- (void)parseStyleElement:(IJSVGXMLNode*)element parentNode:(IJSVGGraphicsNode*)parentNode
{
    // Repeating the latest style block cannot change the cascade.
    // Keep registrations separated by other blocks in their existing order.
    if (_lastParsedStyleElement == element) {
        return;
    }
    if ([IJSVGStyleNode consumeElement:element rootElement:IJSVGXMLRoot(_document) viewport:_rootSize styleSheet:_styleSheet]) {
        _lastParsedStyleElement = element;
    }
}

// Coordinate only references can read plain stops without copying an XML tree.
// Restrict this to the same simple leaf syntax handled by applyStopAttributes.
- (BOOL)canReadGradientStopsFromElement:(IJSVGXMLNode*)reference forElement:(IJSVGXMLNode*)element
{
    if (_styleSheet.ruleCount != 0 || IJSVGXMLChildCount(element) != 0 || ![IJSVGXMLLocalName(reference) isEqualToString:@"linearGradient"]) {
        return NO;
    }
    BOOL hasIdentifier = NO;
    IJSVGXMLAttributeList elementAttributeIterator = IJSVGXMLAttributes(element);
    for (IJSVGXMLAttribute* attribute = IJSVGXMLFirstAttribute(&elementAttributeIterator); attribute != NULL; attribute = IJSVGXMLNextAttribute(&elementAttributeIterator)) {
        IJSVGNodeAttribute attributeIdentifier = attribute->identifier;
        if (attributeIdentifier == IJSVGNodeAttributeID) {
            hasIdentifier = attribute->value.length != 0;
        } else if (attributeIdentifier != IJSVGNodeAttributeX1 && attributeIdentifier != IJSVGNodeAttributeX2 && attributeIdentifier != IJSVGNodeAttributeY1 && attributeIdentifier != IJSVGNodeAttributeY2 && attributeIdentifier != IJSVGNodeAttributeHref && attributeIdentifier != IJSVGNodeAttributeXLink) {
            return NO;
        }
    }
    if (!hasIdentifier) {
        return NO;
    }
    IJSVGParserGradientEntry* entry = IJSVGParserGradientEntryForElement(&_gradientCache, _document, reference);
    if (entry != NULL && entry->plainStops) {
        return YES;
    }
    IJSVGXMLAttributeList referenceAttributeIterator = IJSVGXMLAttributes(reference);
    for (IJSVGXMLAttribute* attribute = IJSVGXMLFirstAttribute(&referenceAttributeIterator); attribute != NULL; attribute = IJSVGXMLNextAttribute(&referenceAttributeIterator)) {
        if (attribute->identifier != IJSVGNodeAttributeID) {
            return NO;
        }
    }
    for (IJSVGXMLNode* child = IJSVGXMLFirstChild(reference); child != NULL; child = IJSVGXMLNext(child)) {
        if (IJSVGXMLKind(child) != IJSVGXMLNodeKindElement || ![IJSVGXMLLocalName(child) isEqualToString:@"stop"]) {
            return NO;
        }
        IJSVGXMLNode* stop = (IJSVGXMLNode*)child;
        if (IJSVGXMLChildCount(stop) != 0) {
            return NO;
        }
        IJSVGXMLAttributeList stopAttributeIterator = IJSVGXMLAttributes(stop);
        for (IJSVGXMLAttribute* attribute = IJSVGXMLFirstAttribute(&stopAttributeIterator); attribute != NULL; attribute = IJSVGXMLNextAttribute(&stopAttributeIterator)) {
            IJSVGNodeAttribute attributeIdentifier = attribute->identifier;
            if (attributeIdentifier != IJSVGNodeAttributeOffset && attributeIdentifier != IJSVGNodeAttributeStopColor && attributeIdentifier != IJSVGNodeAttributeStopOpacity) {
                return NO;
            }
        }
    }

    // The source syntax is stable for this parse, but each use still creates its
    // own stops.
    if (entry != NULL) {
        entry->plainStops = YES;
    }
    return YES;
}

- (IJSVGNode*)parseLinearGradientElement:(IJSVGXMLNode*)element parentNode:(IJSVGGraphicsNode*)parentNode deferredAttributes:(IJSVGNodeDeferredAttributes*)deferredAttributes
{
    IJSVGLinearGradient* node = [[IJSVGLinearGradient alloc] init];
    IJSVGMarkBuiltInNode(node, IJSVGNodeTypeLinearGradient);
    node.units = IJSVGUnitObjectBoundingBox;
    IJSVGPreserveElementName(node, element);
    [node addTraits:IJSVGNodeTraitPaintable];
    node.reference = [self referenceForElement:element];
    NSString* identifier = node.reference.fragmentIdentifier;
    if (identifier != nil) {
        IJSVGXMLNode* source = [self detachedElementWithIdentifier:identifier];
        if ([self canReadGradientStopsFromElement:source forElement:element]) {
            node.identifier = IJSVGXMLAttributeValue(IJSVGXMLAttributeForIdentifier(element, IJSVGNodeAttributeID));
            [self parseLinearGeometry:node element:element attributes:IJSVGXMLAttributes(element)];
            [self populateGradient:node fromElement:source];
            return node;
        }
    }
    IJSVGInheritedElement* input = identifier == nil ? nil : [self inheritedElementForElement:element visiting:NULL];
    CFDictionaryRef previousScope = _selectorScope;
    if (input.hasReference) {
        _selectorScope = [self selectorScopeForInheritedElement:input];
    }
    @try {
        [self computeAttributesFromElement:element onNode:node input:input deferredAttributes:deferredAttributes];
        [self parseLinearGeometry:node element:element attributes:input != nil ? input.attributes : IJSVGXMLAttributes(element)];
        [self populateGradient:node fromElement:input != nil ? input.childrenElement : element];
    } @finally {
        _selectorScope = previousScope;
    }
    return node;
}

- (IJSVGNode*)parseRadialGradientElement:(IJSVGXMLNode*)element parentNode:(IJSVGGraphicsNode*)parentNode deferredAttributes:(IJSVGNodeDeferredAttributes*)deferredAttributes
{
    IJSVGRadialGradient* node = [[IJSVGRadialGradient alloc] init];
    IJSVGMarkBuiltInNode(node, IJSVGNodeTypeRadialGradient);
    node.units = IJSVGUnitObjectBoundingBox;
    IJSVGPreserveElementName(node, element);
    [node addTraits:IJSVGNodeTraitPaintable];
    node.reference = [self referenceForElement:element];
    IJSVGInheritedElement* input = node.reference.fragmentIdentifier == nil ? nil : [self inheritedElementForElement:element visiting:NULL];
    CFDictionaryRef previousScope = _selectorScope;
    if (input.hasReference) {
        _selectorScope = [self selectorScopeForInheritedElement:input];
    }
    @try {
        [self computeAttributesFromElement:element onNode:node input:input deferredAttributes:deferredAttributes];
        [self parseRadialGeometry:node element:element attributes:input != nil ? input.attributes : IJSVGXMLAttributes(element)];
        [self populateGradient:node fromElement:input != nil ? input.childrenElement : element];
    } @finally {
        _selectorScope = previousScope;
    }
    return node;
}

- (IJSVGNode*)parseStopElement:(IJSVGXMLNode*)element parentNode:(IJSVGGraphicsNode*)parentNode deferredAttributes:(IJSVGNodeDeferredAttributes*)deferredAttributes
{
    IJSVGStop* node = [[IJSVGStop alloc] init];
    IJSVGMarkBuiltInNode(node, IJSVGNodeTypeStop);
    IJSVGPreserveElementName(node, element);

    if ((parentNode.nodeTraits & IJSVGNodeTypeTraitGroup) != 0) {
        IJSVGGroup* group = (IJSVGGroup*)parentNode;
        [group addChild:node];
    }
    [self computeAttributesFromElement:element onNode:node ignoredAttributes:nil deferredAttributes:deferredAttributes];
    return node;
}

- (NSDictionary<NSString*, id>*)customPropertiesForNode:(IJSVGNode*)node style:(IJSVGStyleSheetStyle*)style inlineStyle:(IJSVGStyleSheetStyle*)inlineStyle
{
    NSDictionary<NSString*, id>* inherited = nil;
    if (self.customProperties != nil) {
        for (IJSVGNode* parent = node.styleParent; parent != nil; parent = parent.styleParent) {
            inherited = [self.customProperties objectForKey:parent];
            if (inherited != nil) {
                break;
            }
        }
    }
    if (!style.hasCustomProperties && !inlineStyle.hasCustomProperties) {
        return inherited;
    }
    NSMutableDictionary<NSString*, NSString*>* declarations = [[NSMutableDictionary alloc] init];
    IJSVGStyleSheetStyle* __unsafe_unretained sources[] = { style, inlineStyle };
    for (NSUInteger index = 0; index < 2; index++) {
        IJSVGStyleSheetStyle* source = sources[index];
        if (!source.hasCustomProperties) {
            continue;
        }
        for (NSString* property in source.properties) {
            if (![property hasPrefix:@"--"]) {
                continue;
            }
            if (source == inlineStyle && [style suppressesNormalInlineProperty:property] && ![inlineStyle isPropertyImportant:property]) {
                continue;
            }
            NSString* declaration = [source property:property];
            if (source == inlineStyle && IJSVGCSSWideKeywordFromString(declaration) == IJSVGCSSWideKeywordRevertLayer) {
                continue;
            }
            declarations[property] = declaration;
        }
    }
    NSDictionary<NSString*, id>* result = IJSVGCSSResolveCustomProperties(declarations, inherited);
    if (self.customProperties == nil) {
        self.customProperties = [NSMapTable weakToStrongObjectsMapTable];
    }
    [self.customProperties setObject:result forKey:node];
    return result;
}

- (void)applyPathValue:(NSString*)value toNode:(IJSVGNode*)node css:(BOOL)css fallback:(NSString*)fallback
{
    if (!css && node.type != IJSVGNodeTypePath) {
        return;
    }
    NSString* pathData = value;
    if (css) {
        switch (IJSVGCSSWideKeywordFromString(value)) {
            case IJSVGCSSWideKeywordInherit: {
                IJSVGNode* parent = node.styleParent;
                pathData = parent.type == IJSVGNodeTypePath ? ((IJSVGPath*)parent).markerPathData : [self.inheritedPathData objectForKey:parent];
                break;
            }
            case IJSVGCSSWideKeywordInitial:
            case IJSVGCSSWideKeywordUnset: {
                pathData = nil;
                break;
            }
            case IJSVGCSSWideKeywordRevert:
            case IJSVGCSSWideKeywordRevertLayer: {
                pathData = fallback;
                break;
            }
            case IJSVGCSSWideKeywordUnknown: {
                pathData = IJSVGCSSPathDataFromString(value);
                break;
            }
        }
    }
    if (node.type != IJSVGNodeTypePath) {
        if (pathData != nil) {
            if (self.inheritedPathData == nil) {
                self.inheritedPathData = [NSMapTable weakToStrongObjectsMapTable];
            }
            [self.inheritedPathData setObject:pathData forKey:node];
        } else {
            [self.inheritedPathData removeObjectForKey:node];
        }
    } else {
        IJSVGPath* path = (IJSVGPath*)node;
        [path resetPathForParsing];
        [self applyPathData:pathData toNode:path];
        path.markerPathData = pathData;
    }
}

- (void)applyPathData:(NSString*)pathData toNode:(IJSVGPath*)node
{
    [self applyPathBytes:pathData.UTF8String length:[pathData lengthOfBytesUsingEncoding:NSUTF8StringEncoding] toNode:node];
}

- (void)applyPathBytes:(const char*)characters length:(NSUInteger)length toNode:(IJSVGPath*)node
{
    if (characters == NULL) {
        return;
    }
    if (_parsedPathCache == NULL) {
        _parsedPathCache = IJSVGParsedPathCacheCreate();
    }
    CGPathRef cachedPath = IJSVGParsedPathCacheCopyBytes(_parsedPathCache, characters, length, IJSVGParsedPathData);
    if (cachedPath != NULL) {
        node.path = (CGMutablePathRef)cachedPath;
        CGPathRelease(cachedPath);
        return;
    }
    BOOL mayHavePointSubpaths = IJSVGAppendPathDataCheckingPointSubpaths(node.path, characters, length, _commandDataStream);
    CGPathRef cached = CGPathCreateCopy(node.path);
    if (!mayHavePointSubpaths) {
        [node cachePointSubpaths:NO forPath:cached];
    }
    IJSVGParsedPathCacheStoreBytes(_parsedPathCache, characters, length, IJSVGParsedPathData, cached);
    CGPathRelease(cached);
}

- (IJSVGNode*)parsePathElement:(IJSVGXMLNode*)element parentNode:(IJSVGGraphicsNode*)parentNode deferredAttributes:(IJSVGNodeDeferredAttributes*)deferredAttributes
{
    IJSVGPath* node = [[IJSVGPath alloc] init];
    IJSVGMarkBuiltInNode(node, IJSVGNodeTypePath);
    IJSVGPreserveElementName(node, element);
    if ((parentNode.nodeTraits & IJSVGNodeTypeTraitGroup) != 0) {
        IJSVGGroup* group = (IJSVGGroup*)parentNode;
        [group addChild:node];
    }

    [self computeAttributesFromElement:element onNode:node ignoredAttributes:nil deferredAttributes:deferredAttributes];
    return node;
}

- (IJSVGNode*)parseLineElement:(IJSVGXMLNode*)element parentNode:(IJSVGGraphicsNode*)parentNode deferredAttributes:(IJSVGNodeDeferredAttributes*)deferredAttributes
{
    IJSVGPath* node = [[IJSVGLine alloc] init];
    IJSVGMarkBuiltInNode(node, IJSVGNodeTypeLine);
    IJSVGPreserveElementName(node, element);

    if ((parentNode.nodeTraits & IJSVGNodeTypeTraitGroup) != 0) {
        IJSVGGroup* group = (IJSVGGroup*)parentNode;
        [group addChild:node];
    }

    [self computeAttributesFromElement:element onNode:node ignoredAttributes:nil deferredAttributes:deferredAttributes];

    return node;
}

- (IJSVGNode*)parsePolyLineElement:(IJSVGXMLNode*)element parentNode:(IJSVGGraphicsNode*)parentNode deferredAttributes:(IJSVGNodeDeferredAttributes*)deferredAttributes
{
    IJSVGPath* node = [[IJSVGPolyline alloc] init];
    IJSVGMarkBuiltInNode(node, IJSVGNodeTypePolyline);
    IJSVGPreserveElementName(node, element);
    if ((parentNode.nodeTraits & IJSVGNodeTypeTraitGroup) != 0) {
        IJSVGGroup* group = (IJSVGGroup*)parentNode;
        [group addChild:node];
    }

    [self computeAttributesFromElement:element onNode:node ignoredAttributes:nil deferredAttributes:deferredAttributes];

    return node;
}

- (IJSVGNode*)parsePolygonElement:(IJSVGXMLNode*)element parentNode:(IJSVGGraphicsNode*)parentNode deferredAttributes:(IJSVGNodeDeferredAttributes*)deferredAttributes
{
    IJSVGPath* node = [[IJSVGPolygon alloc] init];
    IJSVGMarkBuiltInNode(node, IJSVGNodeTypePolygon);
    IJSVGPreserveElementName(node, element);
    if ((parentNode.nodeTraits & IJSVGNodeTypeTraitGroup) != 0) {
        IJSVGGroup* group = (IJSVGGroup*)parentNode;
        [group addChild:node];
    }

    [self computeAttributesFromElement:element onNode:node ignoredAttributes:nil deferredAttributes:deferredAttributes];

    return node;
}

- (IJSVGNode*)parseEllipseElement:(IJSVGXMLNode*)element parentNode:(IJSVGGraphicsNode*)parentNode deferredAttributes:(IJSVGNodeDeferredAttributes*)deferredAttributes
{
    IJSVGPath* node = [[IJSVGEllipse alloc] init];
    IJSVGMarkBuiltInNode(node, IJSVGNodeTypeEllipse);
    IJSVGPreserveElementName(node, element);

    if ((parentNode.nodeTraits & IJSVGNodeTypeTraitGroup) != 0) {
        IJSVGGroup* group = (IJSVGGroup*)parentNode;
        [group addChild:node];
    }

    [self computeAttributesFromElement:element onNode:node ignoredAttributes:nil deferredAttributes:deferredAttributes];

    return node;
}

- (IJSVGNode*)parseCircleElement:(IJSVGXMLNode*)element parentNode:(IJSVGGraphicsNode*)parentNode deferredAttributes:(IJSVGNodeDeferredAttributes*)deferredAttributes
{
    IJSVGPath* node = [[IJSVGCircle alloc] init];
    IJSVGMarkBuiltInNode(node, IJSVGNodeTypeCircle);
    IJSVGPreserveElementName(node, element);

    if ((parentNode.nodeTraits & IJSVGNodeTypeTraitGroup) != 0) {
        IJSVGGroup* group = (IJSVGGroup*)parentNode;
        [group addChild:node];
    }

    [self computeAttributesFromElement:element onNode:node ignoredAttributes:nil deferredAttributes:deferredAttributes];

    return node;
}

- (IJSVGNode*)parseGroupElement:(IJSVGXMLNode*)element parentNode:(IJSVGGraphicsNode*)parentNode nodeType:(IJSVGNodeType)nodeType deferredAttributes:(IJSVGNodeDeferredAttributes*)deferredAttributes
{
    IJSVGGroup* node = [[IJSVGNodeClassForType(nodeType) alloc] init];
    node.type = nodeType;
    IJSVGMarkBuiltInNode(node, nodeType);
    IJSVGPreserveElementName(node, element);
    if ((parentNode.nodeTraits & IJSVGNodeTypeTraitGroup) != 0) {
        IJSVGGroup* group = (IJSVGGroup*)parentNode;
        [group addChild:node];
    }
    [self computeAttributesFromElement:element onNode:node ignoredAttributes:nil deferredAttributes:deferredAttributes];

    // recursively compute children
    [self computeElement:element parentNode:node];
    return node;
}

// Skips root preparation when definition indexing has been cancelled.
- (void)parseSVGElement:(IJSVGXMLNode*)element ontoNode:(IJSVGRootNode*)node parentNode:(IJSVGGraphicsNode*)parentNode deferredAttributes:(IJSVGNodeDeferredAttributes*)deferredAttributes recursive:(BOOL)recursive
{
    node.name = nil;
    IJSVGPreserveElementName(node, element);
    if ((parentNode.nodeTraits & IJSVGNodeTypeTraitGroup) != 0) {
        IJSVGGroup* group = (IJSVGGroup*)parentNode;
        [group addChild:node];
    }

    [self parseDefElement:element parentNode:node recursive:NO];
    if (IJSVGCancellationIsCancelled(_cancellation)) {
        return;
    }

    if (parentNode != nil) {
        node.overflowVisibility = IJSVGOverflowVisibilityHidden;
    }

    // if we are the root node and not a nested SVG, disable transforms
    IJSVGBitFlags* ignored = nil;
    if (parentNode == nil) {
        ignored = [[IJSVGBitFlags64 alloc] init];
        [ignored setBit:IJSVGNodeAttributeTransform];
    }

    [self computeAttributesFromElement:element onNode:node ignoredAttributes:ignored deferredAttributes:deferredAttributes];

    // Only the outer document needs intrinsic size inference. A nested SVG
    // defaults to the containing viewport and may have no viewBox at all.
    if (parentNode == nil) {
        [self computeViewBoxForRootNode:node];
        [self inferDefaultIntrinsicSizeAndViewBoxForRootNode:node];
    }

    // recursively compute children
    if (recursive == YES) {
        [self computeElement:element parentNode:node];
    }
}

- (IJSVGNode*)parseSVGElement:(IJSVGXMLNode*)element parentNode:(IJSVGGraphicsNode*)parentNode deferredAttributes:(IJSVGNodeDeferredAttributes*)deferredAttributes
{
    IJSVGRootNode* node = [[IJSVGRootNode alloc] init];
    IJSVGMarkBuiltInNode(node, IJSVGNodeTypeSVG);
    [self parseSVGElement:element ontoNode:node parentNode:parentNode deferredAttributes:deferredAttributes recursive:YES];
    return node;
}

- (IJSVGNode*)parseRectElement:(IJSVGXMLNode*)element parentNode:(IJSVGGraphicsNode*)parentNode deferredAttributes:(IJSVGNodeDeferredAttributes*)deferredAttributes
{
    IJSVGPath* node = [[IJSVGRect alloc] init];
    IJSVGMarkBuiltInNode(node, IJSVGNodeTypeRect);
    IJSVGPreserveElementName(node, element);

    if ((parentNode.nodeTraits & IJSVGNodeTypeTraitGroup) != 0) {
        IJSVGGroup* group = (IJSVGGroup*)parentNode;
        [group addChild:node];
    }

    [self computeAttributesFromElement:element onNode:node ignoredAttributes:nil deferredAttributes:deferredAttributes];

    return node;
}

- (IJSVGNode*)parseImageElement:(IJSVGXMLNode*)element parentNode:(IJSVGGraphicsNode*)parentNode deferredAttributes:(IJSVGNodeDeferredAttributes*)deferredAttributes
{
    IJSVGImage* node = [[IJSVGImage alloc] init];
    IJSVGMarkBuiltInNode(node, IJSVGNodeTypeImage);
    IJSVGPreserveElementName(node, element);
    if ((parentNode.nodeTraits & IJSVGNodeTypeTraitGroup) != 0) {
        IJSVGGroup* group = (IJSVGGroup*)parentNode;
        [group addChild:node];
    }

    [self computeAttributesFromElement:element onNode:node ignoredAttributes:nil deferredAttributes:deferredAttributes];

    [node loadFromString:node.reference.href];
    return node;
}

- (IJSVGNode*)parseSymbolElement:(IJSVGXMLNode*)element parentNode:(IJSVGGraphicsNode*)parentNode
{
    IJSVGRootNode* node = [[IJSVGSymbol alloc] init];
    IJSVGMarkBuiltInNode(node, IJSVGNodeTypeSymbol);
    node.type = IJSVGNodeTypeSymbol;
    IJSVGPreserveElementName(node, element);
    node.parentNode = parentNode;
    node.overflowVisibility = IJSVGOverflowVisibilityHidden;

    // Symbols inherit presentation properties from their use element.
    node.lineCapStyle = IJSVGLineCapStyleInherit;
    node.lineJoinStyle = IJSVGLineJoinStyleInherit;
    node.strokeMiterLimit = [node.strokeMiterLimit lengthWithInheritance:YES];
    node.strokeDashArrayCount = IJSVGInheritedIntegerValue;
    IJSVGNodeDeferredAttributes deferredAttributes = { 0 };
    [self computeAttributesFromElement:element onNode:node ignoredAttributes:nil deferredAttributes:&deferredAttributes];
    node.width = parentNode.width ?: node.width ?
                                                : IJSVGOnePercentageUnitLength;
    node.height = parentNode.height ?: node.height ?
                                                   : IJSVGOnePercentageUnitLength;
    node.shouldRender = YES;
    [self computeElement:element parentNode:node];
    IJSVGApplyDeferredAttributes(&deferredAttributes, node, self, element);
    [node postProcess];
    return node;
}

- (IJSVGNode*)parseUseElement:(IJSVGXMLNode*)element parentNode:(IJSVGGraphicsNode*)parentNode deferredAttributes:(IJSVGNodeDeferredAttributes*)deferredAttributes
{
    IJSVGUse* node = [[IJSVGUse alloc] init];
    IJSVGMarkBuiltInNode(node, IJSVGNodeTypeUse);
    IJSVGPreserveElementName(node, element);
    IJSVGGroup* parentGroup = (parentNode.nodeTraits & IJSVGNodeTypeTraitGroup) != 0 ? (IJSVGGroup*)parentNode : nil;
    [parentGroup addChild:node];
    [self computeAttributesFromElement:element onNode:node ignoredAttributes:nil deferredAttributes:deferredAttributes];
    NSString* xlinkID = node.reference.fragmentIdentifier;
    IJSVGXMLNode* detachedElement = xlinkID == nil ? nil : [self detachedElementWithIdentifier:xlinkID];
    if (xlinkID != nil && [self isElement:element decedentOf:detachedElement]) {
        [self recursionDetectedOn:element decendentOf:detachedElement identifier:xlinkID];
        [parentGroup removeChild:node];
        *deferredAttributes = (IJSVGNodeDeferredAttributes) { 0 };
        return nil;
    }
    [self computeElement:element parentNode:node];
    if (xlinkID == nil) {
        return node;
    }

    if (detachedElement == nil || [self.activeReferences containsObject:xlinkID]) {
        return node;
    }
    CFDictionaryRef previousScope = _selectorScope;
    _selectorScope = NULL;
    if (_styleSheet.requiresSelectorTree) {
        _selectorScope = IJSVGParserSelectorValue(_selectorScopes, detachedElement);
        if (_selectorScope == NULL) {
            if (_selectorScopes == NULL) {
                _selectorScopes = IJSVGParserSelectorTableCreate();
            }
            CFMutableDictionaryRef scope = IJSVGParserSelectorTableCreate();
            CFDictionarySetValue(_selectorScopes, detachedElement, scope);
            CFRelease(scope);
            _selectorScope = scope;
            [self buildSelectorTreeForElement:detachedElement nodes:scope];
        }
    }
    [self.activeReferences addObject:xlinkID];
    @try {
        IJSVGNodeType type = IJSVGXMLType(detachedElement);
        IJSVGNode* shadowNode = type == IJSVGNodeTypeSymbol ? [self parseSymbolElement:detachedElement parentNode:node] : [self parseElement:detachedElement parentNode:node];
        if (shadowNode != nil) {
            [node addChild:shadowNode];
        }
    } @finally {
        [self.activeReferences removeObject:xlinkID];
        _selectorScope = previousScope;
    }
    return node;
}

- (IJSVGNode*)parsePatternElement:(IJSVGXMLNode*)element parentNode:(IJSVGGraphicsNode*)parentNode deferredAttributes:(IJSVGNodeDeferredAttributes*)deferredAttributes
{
    IJSVGPattern* node = [[IJSVGPattern alloc] init];
    IJSVGMarkBuiltInNode(node, IJSVGNodeTypePattern);
    IJSVGPreserveElementName(node, element);
    node.parentNode = parentNode;
    node.units = IJSVGUnitObjectBoundingBox;
    node.contentUnits = IJSVGUnitUserSpaceOnUse;
    [node addTraits:IJSVGNodeTraitPaintable];
    node.reference = [self referenceForElement:element];
    IJSVGInheritedElement* input = node.reference.fragmentIdentifier == nil ? nil : [self inheritedElementForElement:element visiting:NULL];
    CFDictionaryRef previousScope = _selectorScope;
    if (input.hasReference) {
        _selectorScope = [self selectorScopeForInheritedElement:input];
    }
    @try {
        [self computeAttributesFromElement:element onNode:node input:input deferredAttributes:deferredAttributes];
        [self computeElement:input != nil ? input.childrenElement : element parentNode:node];
    } @finally {
        _selectorScope = previousScope;
    }
    return node;
}

- (IJSVGNode*)parseClipPathElement:(IJSVGXMLNode*)element parentNode:(IJSVGGraphicsNode*)parentNode deferredAttributes:(IJSVGNodeDeferredAttributes*)deferredAttributes
{
    IJSVGClipPath* node = [[IJSVGClipPath alloc] init];
    IJSVGMarkBuiltInNode(node, IJSVGNodeTypeClipPath);
    IJSVGPreserveElementName(node, element);
    node.parentNode = parentNode;

    [self computeAttributesFromElement:element onNode:node ignoredAttributes:nil deferredAttributes:deferredAttributes];

    [self computeElement:element parentNode:node];

    return node;
}

// Stops constructing filter primitives after cancellation.
- (void)parseFilterChildren:(IJSVGXMLNode*)element parentNode:(IJSVGGroup*)node
{
    for (IJSVGXMLNode* child = IJSVGXMLFirstChild(element); child != NULL; child = IJSVGXMLNext(child)) {
        if (IJSVGCancellationIsCancelled(_cancellation)) {
            break;
        }
        IJSVGNodeType type = IJSVGXMLType(child);
        if ([IJSVGFilterPrimitive type:node.type acceptsChildType:type]) {
            [self parseFilterPrimitiveElement:(IJSVGXMLNode*)child parentNode:node];
        }
    }
}

- (IJSVGNode*)filterReferenceWithIdentifier:(NSString*)identifier referencingNode:(IJSVGGraphicsNode*)node element:(IJSVGXMLNode*)element
{
    if (self.activeFilterReferences == nil) {
        self.activeFilterReferences = [[NSMutableSet alloc] init];
    }
    if ([self.activeFilterReferences containsObject:identifier]) {
        return nil;
    }
    [self.activeFilterReferences addObject:identifier];
    @try {
        return [self computeDetachedNodeWithIdentifier:identifier referencingNode:node element:element];
    } @finally {
        [self.activeFilterReferences removeObject:identifier];
    }
}

- (NSArray<IJSVGFilter*>*)filtersForValue:(NSString*)value referencingNode:(IJSVGGraphicsNode*)node element:(IJSVGXMLNode*)element
{
    NSArray<NSString*>* identifiers = _parsedFilterReferences[value];
    NSMutableArray<IJSVGFilter*>* filters = [[NSMutableArray alloc] init];
    if (identifiers == nil) {
        IJSVGStringBytes source = IJSVGStringGetBytes(value);
        IJSVGCSSComponents components;
        BOOL valid = IJSVGCSSComponentsCreate(source.bytes, source.length, &components);
        BOOL urlsOnly = YES;
        NSMutableArray<NSString*>* parsedIdentifiers = nil;
        for (NSUInteger index = 0; valid && index < components.count; index = components.values[index].next) {
            const IJSVGCSSComponent* component = components.values + index;
            IJSVGFilter* filter = nil;
            if (component->kind == IJSVGCSSComponentFunction && component->function == IJSVGCSSFunctionURL) {
                NSString* identifier = IJSVGCSSURLIdentifier(&components, component, YES);
                if (identifier != nil && IJSVGXMLType([self detachedElementWithIdentifier:identifier]) == IJSVGNodeTypeFilter) {
                    filter = (IJSVGFilter*)[self filterReferenceWithIdentifier:identifier referencingNode:node element:element];
                    if (urlsOnly) {
                        if (parsedIdentifiers == nil) {
                            parsedIdentifiers = [[NSMutableArray alloc] init];
                        }
                        [parsedIdentifiers addObject:identifier];
                    }
                }
            } else {
                urlsOnly = NO;
                filter = IJSVGCSSColorFilter(&components, index) ?: IJSVGCSSSpatialFilter(&components, index);
            }
            valid = filter != nil;
            if (valid) {
                [filters addObject:filter];
            }
        }
        IJSVGCSSComponentsRelease(&components);
        if (valid && urlsOnly && value.length <= 4096 && _parsedFilterReferences.count < 128) {
            if (_parsedFilterReferences == nil) {
                _parsedFilterReferences = [[NSMutableDictionary alloc] init];
            }
            _parsedFilterReferences[value] = parsedIdentifiers.copy ?: @[];
        }
        return valid ? filters : @[];
    }
    for (NSString* identifier in identifiers) {
        IJSVGXMLNode* definition = [self detachedElementWithIdentifier:identifier];
        if (IJSVGXMLType(definition) != IJSVGNodeTypeFilter) {
            return @[];
        }
        IJSVGFilter* filter = (IJSVGFilter*)[self filterReferenceWithIdentifier:identifier referencingNode:node element:element];
        if (filter == nil) {
            return @[];
        }
        [filters addObject:filter];
    }
    return filters;
}

/// Parses a filter primitive, reusing the state of an identical plain element.
- (IJSVGFilterPrimitive*)parseFilterPrimitiveElement:(IJSVGXMLNode*)element parentNode:(IJSVGGroup*)parentNode
{
    IJSVGNodeType type = IJSVGXMLType(element);

    // Plain primitives depend only on their element type and literal attribute
    // bytes. Exported filters repeat the same primitives many times.
    uint8_t key[IJSVGPlainPrimitiveKeyCapacity];
    size_t keyLength = 0;
    BOOL plain = _styleSheet.ruleCount == 0 && _attributeInput.element != element && IJSVGPlainPrimitiveKey(element, key, &keyLength);
    IJSVGFilterPrimitive* template = plain ? (__bridge IJSVGFilterPrimitive*)IJSVGByteCacheGetValue(_plainPrimitiveTemplates, key, keyLength) : nil;
    if (template != nil) {
        IJSVGFilterPrimitive* node = [self plainPrimitiveFromTemplate:template element:element];
        [parentNode addChild:node];
        return node;
    }
    IJSVGFilterPrimitive* node = [[IJSVGNodeClassForType(type) alloc] init];
    node.type = type;
    IJSVGMarkBuiltInNode(node, type);
    IJSVGPreserveElementName(node, element);
    [parentNode addChild:node];

    IJSVGNodeDeferredAttributes deferredAttributes = { 0 };
    [self computeAttributesFromElement:element onNode:node ignoredAttributes:nil deferredAttributes:&deferredAttributes];
    IJSVGApplyDeferredAttributes(&deferredAttributes, node, self, element);
    if (plain && IJSVGByteCacheGetCount(_plainPrimitiveTemplates) < 256) {
        if (_plainPrimitiveTemplates == NULL) {
            _plainPrimitiveTemplates = IJSVGByteCacheCreate(256, 256 * 1024);
        }
        IJSVGFilterPrimitive* snapshot = [self plainPrimitiveFromTemplate:node element:element];
        snapshot.styleParent = nil;
        IJSVGByteCacheSetValue(_plainPrimitiveTemplates, key, keyLength, (__bridge CFTypeRef)snapshot);
    }

    [self parseFilterChildren:element parentNode:node];
    if (node.type == IJSVGNodeTypeFilterImage) {
        IJSVGFilterImagePrimitive* imagePrimitive = (IJSVGFilterImagePrimitive*)node;
        NSString* href = imagePrimitive.reference.href;
        NSString* identifier = imagePrimitive.reference.fragmentIdentifier;
        if (href != nil) {
            NSMutableDictionary<NSString*, NSString*>* parameters = node.parameters.mutableCopy;
            parameters[IJSVGAttributeHref] = href;
            [parameters removeObjectForKey:IJSVGAttributeXLink];
            node.parameters = parameters;
        }
        if (identifier != nil) {
            node.imageNode = [self filterReferenceWithIdentifier:identifier referencingNode:node element:element];
            [node removeChild:node.imageNode];
        } else if (href.length != 0) {
            IJSVGImage* image = [[IJSVGImage alloc] init];
            IJSVGMarkBuiltInNode(image, IJSVGNodeTypeImage);
            if ([href hasPrefix:@"data:"]) {
                [image loadFromString:href];
            } else {
                [image loadFromURL:[NSURL URLWithString:href relativeToURL:_fileURL]];
            }
            node.image = image.CGImage;
            node.embeddedSVG = image.embeddedSVG;
        }
    }
    return node;
}

- (IJSVGNode*)parseFilterElement:(IJSVGXMLNode*)element parentNode:(IJSVGGraphicsNode*)parentNode deferredAttributes:(IJSVGNodeDeferredAttributes*)deferredAttributes
{
    IJSVGFilter* node = [[IJSVGFilter alloc] init];
    IJSVGMarkBuiltInNode(node, IJSVGNodeTypeFilter);
    IJSVGPreserveElementName(node, element);
    node.parentNode = parentNode;

    [self computeAttributesFromElement:element onNode:node ignoredAttributes:nil deferredAttributes:deferredAttributes];

    NSString* identifier = node.reference.fragmentIdentifier;
    if (identifier != nil) {
        IJSVGNode* inherited = [self filterReferenceWithIdentifier:identifier referencingNode:node element:element];
        if ((inherited.nodeTraits & IJSVGNodeTypeTraitFilter) != 0) {
            IJSVGFilter* template = (IJSVGFilter*)inherited;
            if (IJSVGXMLAttributeForIdentifier(element, IJSVGNodeAttributeX) == nil) {
                node.x = template.x;
            }
            if (IJSVGXMLAttributeForIdentifier(element, IJSVGNodeAttributeY) == nil) {
                node.y = template.y;
            }
            if (IJSVGXMLAttributeForIdentifier(element, IJSVGNodeAttributeWidth) == nil) {
                node.width = template.width;
            }
            if (IJSVGXMLAttributeForIdentifier(element, IJSVGNodeAttributeHeight) == nil) {
                node.height = template.height;
            }
            if (IJSVGXMLAttributeForIdentifier(element, IJSVGNodeAttributeFilterUnits) == nil) {
                node.units = template.units;
            }
            if (IJSVGXMLAttributeForIdentifier(element, IJSVGNodeAttributePrimitiveUnits) == nil) {
                node.contentUnits = template.contentUnits;
            }
            if (node.filterColorInterpolation == IJSVGColorInterpolationUnspecified) {
                node.filterColorInterpolation = template.filterColorInterpolation;
            }
            [self parseFilterChildren:element parentNode:node];
            if (node.children.count == 0) {
                for (IJSVGFilterPrimitive* primitive in template.primitives) {
                    IJSVGFilterPrimitive* copy = primitive.copy;
                    copy.parentNode = nil;
                    [node addChild:copy];
                }
            }
            return node;
        }
    }
    [self parseFilterChildren:element parentNode:node];
    return node;
}

- (IJSVGNode*)parseMaskElement:(IJSVGXMLNode*)element parentNode:(IJSVGGraphicsNode*)parentNode deferredAttributes:(IJSVGNodeDeferredAttributes*)deferredAttributes
{
    IJSVGMask* node = [[IJSVGMask alloc] init];
    IJSVGMarkBuiltInNode(node, IJSVGNodeTypeMask);
    IJSVGPreserveElementName(node, element);
    node.parentNode = parentNode;

    [self computeAttributesFromElement:element onNode:node ignoredAttributes:nil deferredAttributes:deferredAttributes];

    [self computeElement:element parentNode:node];
    return node;
}

- (void)parseDefElement:(IJSVGXMLNode*)element parentNode:(IJSVGGraphicsNode*)parentNode recursive:(BOOL)recursive
{
    [IJSVGDefinitions consumeElement:element parser:self parentNode:parentNode recursive:recursive];
}

- (void)parseTitleElement:(IJSVGXMLNode*)element parentNode:(IJSVGGraphicsNode*)parentNode deferredAttributes:(IJSVGNodeDeferredAttributes*)deferredAttributes
{
    [IJSVGTitleNode consumeElement:element parentNode:parentNode];
}

- (void)parseDescElement:(IJSVGXMLNode*)element parentNode:(IJSVGGraphicsNode*)parentNode deferredAttributes:(IJSVGNodeDeferredAttributes*)deferredAttributes
{
    [IJSVGDescriptionNode consumeElement:element parentNode:parentNode];
}

#pragma mark References

- (IJSVGReference*)referenceFromAttributes:(const IJSVGReferenceAttributes*)attributes
{
    IJSVGXMLAttribute* attribute = attributes->href ?: attributes->namespacedHref ?
                                                                                  : attributes->legacyHref;
    NSString* href = IJSVGXMLAttributeValue(attribute);
    if (href == nil) {
        return IJSVGEmptyReference();
    }
    IJSVGReference* reference = _referenceValues[href];
    if (reference == nil) {
        reference = [[IJSVGReference alloc] initWithHref:href];
        if (_referenceValues == nil) {
            _referenceValues = [[NSMutableDictionary alloc] init];
        }
        _referenceValues[href] = reference;
    }
    return reference;
}

- (IJSVGReference*)referenceForElement:(IJSVGXMLNode*)element
{
    if (element == nil) {
        return nil;
    }
    CFTypeRef* referenceSlot = [self referenceSlotForElement:element];
    IJSVGReference* reference = referenceSlot != NULL ? (__bridge IJSVGReference*)*referenceSlot : [_references objectForKey:IJSVGXMLKey(element)];
    if (reference == nil) {
        IJSVGReferenceAttributes attributes = { nil, nil, nil };
        IJSVGXMLAttributeList elementAttributes = IJSVGXMLAttributes(element);
        IJSVGXMLAttributeList elementAttributeIterator = elementAttributes;
        for (IJSVGXMLAttribute* attribute = IJSVGXMLFirstAttribute(&elementAttributeIterator); attribute != NULL; attribute = IJSVGXMLNextAttribute(&elementAttributeIterator)) {
            if (strcmp(attribute->name, "href") != 0) {
                continue;
            }
            IJSVGReadReferenceAttribute(attribute, &attributes);
            if (attributes.href != nil) {
                break;
            }
        }
        reference = [self referenceFromAttributes:&attributes];
        if (referenceSlot != NULL) {
            *referenceSlot = CFBridgingRetain(reference);
        } else {
            if (_references == nil) {
                _references = IJSVGParserElementMapTable();
            }
            [_references setObject:reference forKey:IJSVGXMLKey(element)];
        }
    }
    return reference;
}

#pragma mark Command Parsing

- (void)parsePolyPoints:(NSString*)points intoPath:(IJSVGPath*)path closePath:(BOOL)closePath
{
    [self parsePolyBytes:points.UTF8String length:[points lengthOfBytesUsingEncoding:NSUTF8StringEncoding] intoPath:path closePath:closePath];
}

- (void)parsePolyBytes:(const char*)characters length:(NSUInteger)length intoPath:(IJSVGPath*)path closePath:(BOOL)closePath
{
    BOOL cacheable = characters != NULL && CGPathIsEmpty(path.path);
    if (cacheable && _parsedPathCache == NULL) {
        _parsedPathCache = IJSVGParsedPathCacheCreate();
    }
    IJSVGParsedPathKind kind = closePath ? IJSVGParsedPathPolygon : IJSVGParsedPathPolyline;
    CGPathRef cached = cacheable ? IJSVGParsedPathCacheCopyBytes(_parsedPathCache, characters, length, kind) : NULL;
    BOOL parsed = cached != NULL;
    if (parsed) {
        path.path = (CGMutablePathRef)cached;
        CGPathRelease(cached);
    } else {
        parsed = IJSVGAppendPolyPoints(path.path, characters, length, closePath, _commandDataStream);
        if (parsed && cacheable) {
            IJSVGParsedPathCacheStoreBytes(_parsedPathCache, characters, length, kind, path.path);
        }
    }
    if (parsed) {
        IJSVGGraphicsNode* referencingNode = nil;
        path.pathUnits = [path contentUnitsWithReferencingNode:&referencingNode];
    }
}

@end
