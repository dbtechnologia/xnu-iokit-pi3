// main.m - Video Player: a movie on a dark stage, its controls under it, or floating over it in full screen
// Copyright (c) 2026 The PureDarwin Project, SPDX-License-Identifier: MPL-2.0 OR BSD-2-Clause
//
// The pictures go to a child surface of the window, so a new one never redraws the window itself. The child
// covers what the view draws there, so in full screen the controls are a second, smaller child above it.

#import <AppKit/AppKit.h>
#import "PDUtility.h"
#import "PDMovie.h"
#include <WindowServer/rpc.h>

#define BAR_H 52
#define FLOAT_H 44
#define FLOAT_MARGIN 16
#define HIDE_AFTER 3.0
#define REST_AFTER 30.0          // paused that long, the video leaves the chip's layer, which the display's sleep does not know
#define JUMP 10.0

enum { PartNone, PartScrub, PartVolume };

static NSArray *movieTypes(void)
{
    return @[ @"mp4", @"m4v", @"mov", @"mkv", @"webm", @"avi", @"mpg", @"mpeg", @"ts", @"m2ts", @"mts", @"3gp", @"flv", @"ogv", @"wmv", @"h264", @"264" ];
}

static NSString *clockText(double t)
{
    long s = t > 0 ? (long)t : 0;

    if (s >= 3600)
        return [NSString stringWithFormat:@"%ld:%02ld:%02ld", s / 3600, s / 60 % 60, s % 60];
    return [NSString stringWithFormat:@"%ld:%02ld", s / 60, s % 60];
}

@interface MovieView : NSView {
    PDMovie *_movie;
    PDMovieInfo _info;
    NSString *_path;
    NSString *_error;
    // the child the pictures go to, and the one of the floating controls
    void *_surface, *_sub, *_presenter;
    void *_barSurface, *_barSub, *_barPresenter;
    NSRect _picture;
    NSRect _floating;
    BOOL _full;
    BOOL _barShown;
    NSTimeInterval _paused;
    NSTimeInterval _lastMove;
    NSTimer *_timer;
    // where the controls were drawn last, in the view
    NSRect _backRect, _playRect, _aheadRect, _scrubRect, _speakerRect, _volumeRect, _fullRect;
    int _dragging;
    double _dragTime;
    BOOL _resume;
    float _volume;
    BOOL _muted;
    BOOL _loop;
    // what the bar shows now, so it is drawn again only when that changes
    NSString *_shownState;
}
- (BOOL)openPath:(NSString *)path;
- (NSString *)path;
- (void)shut;
- (IBAction)togglePlay:(id)sender;
- (IBAction)jumpAhead:(id)sender;
- (IBAction)jumpBack:(id)sender;
- (IBAction)volumeUp:(id)sender;
- (IBAction)volumeDown:(id)sender;
- (IBAction)toggleMute:(id)sender;
- (IBAction)toggleLoop:(id)sender;
- (IBAction)toggleFull:(id)sender;
@end

// the movie's thread asks for memory and hands pictures over, WindowServer's presenter is safe to use from it
static void *movieAcquire(void *ctx, int width, int height, int *pitch)
{
    return _windowServerAcquireFrame(ctx, width, height, pitch);
}

static int movieCommit(void *ctx, void *pixels, int width, int height)
{
    return _windowServerCommitFrame(ctx, pixels, width, height);
}

static void movieCancel(void *ctx, void *pixels)
{
    _windowServerCancelFrame(ctx, pixels);
}

@implementation MovieView

- (instancetype)initWithFrame:(NSRect)frame
{
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];

    if ((self = [super initWithFrame:frame]) == nil)
        return nil;
    _volume = [defaults objectForKey:@"Volume"] != nil ? MAX(0, MIN(1, [defaults floatForKey:@"Volume"])) : 1;
    [self setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    return self;
}

- (void)dealloc
{
    [self shut];
    [_path release];
    [_error release];
    [_shownState release];
    [super dealloc];
}

- (BOOL)isFlipped
{
    return YES;
}

- (BOOL)acceptsFirstResponder
{
    return YES;
}

- (NSString *)path
{
    return _path;
}

- (NSRect)stageRect
{
    NSRect b = [self bounds];

    if (_full)
        return b;
    return NSMakeRect(0, PD_TOOLBAR_H + 1, NSWidth(b), MAX(1, NSHeight(b) - PD_TOOLBAR_H - 1 - BAR_H - PD_STATUS_H));
}

- (NSRect)barRect
{
    NSRect b = [self bounds];

    if (_full) {
        CGFloat w = floor(MIN(NSWidth(b) * .88, 900));
        return NSMakeRect(floor(NSMidX(b) - w / 2), NSMaxY(b) - FLOAT_H - FLOAT_MARGIN, w, FLOAT_H);
    }
    return NSMakeRect(0, NSHeight(b) - PD_STATUS_H - BAR_H, NSWidth(b), BAR_H);
}

// ---- the child surfaces

// a rect of the view as the window server counts, from the window's top left
- (NSPoint)originInWindow:(NSRect)r
{
    NSRect w = [self convertRect:r toView:nil];

    return NSMakePoint(NSMinX(w), NSHeight([[self window] frame]) - NSMaxY(w));
}

- (NSPoint)originOnScreen:(NSRect)r
{
    NSRect f = [[self window] frame], s = [[[self window] screen] frame];
    NSPoint p = [self originInWindow:r];

    return NSMakePoint(NSMinX(f) - NSMinX(s) + p.x, NSMaxY(s) - NSMaxY(f) + p.y);
}

// in full screen, with nothing of others over the movie, its pictures take the chip's own layer
- (void)placeLayer
{
    NSWindow *w = [self window];
    NSPoint at;

    if (_movie == NULL)
        return;
    at = [self originOnScreen:_picture];
    PDMovieSetLayer(_movie, _full && _sub != NULL && [w isKeyWindow] && [NSApp isActive] && NSWidth([w frame]) >= NSWidth([[w screen] frame]) &&
                    NSHeight([w frame]) >= NSHeight([[w screen] frame]) &&
                    (_paused == 0 || [NSDate timeIntervalSinceReferenceDate] - _paused < REST_AFTER), (int)at.x, (int)at.y);
}

- (void)keyNote:(NSNotification *)note
{
    if ([note object] == [self window])
        [self placeLayer];
}

- (void)dropBar
{
    if (_movie != NULL)
        PDMovieSetBar(_movie, NULL, 0, 0, 0, 0, 0);
    if (_barPresenter != NULL)
        _windowServerDestroyFramePresenter(_barPresenter);
    if (_barSurface != NULL)
        _windowServerDestroySubsurface(_barSurface, _barSub);
    _barPresenter = _barSurface = _barSub = NULL;
    _barShown = NO;
}

// the largest picture of the movie's shape that fits the stage, on whole pixels
- (void)placePicture
{
    NSRect stage = [self stageRect], r;
    CGFloat scale;

    if (_movie == NULL || !_info.hasVideo || _sub == NULL)
        return;
    scale = MIN(NSWidth(stage) / _info.width, NSHeight(stage) / _info.height);
    r.size = NSMakeSize(MAX(2, floor(_info.width * scale)), MAX(2, floor(_info.height * scale)));
    r.origin = NSMakePoint(floor(NSMidX(stage) - r.size.width / 2), floor(NSMidY(stage) - r.size.height / 2));
    if (NSEqualRects(r, _picture)) {
        [self placeLayer];
        return;
    }
    _picture = r;
    NSPoint at = [self originInWindow:r];
    _windowServerMoveSubsurface((int)[[self window] windowNumber], _sub, (int)at.x, (int)at.y);
    PDMovieSetSize(_movie, (int)r.size.width, (int)r.size.height);
    [self placeLayer];
}

// a window has no surface until it was shown once, so this is tried again until it holds
- (void)attach
{
    if (_sub != NULL || _surface == NULL || [self window] == nil)
        return;
    _sub = _windowServerAttachSubsurface((int)[[self window] windowNumber], _surface, 0, 0);
    _picture = NSZeroRect;
    [self placePicture];
}

- (void)setFrameSize:(NSSize)size
{
    [super setFrameSize:size];
    [self placePicture];
    [self setNeedsDisplay:YES];
}

// ---- the movie

- (void)movieEnded
{
    if (_movie != NULL)
        PDMoviePause(_movie);
    [self wake];
    [self refresh];
}

static void movieEnd(void *ctx)
{
    (void)ctx;
    // the view looks at the time by itself, this only tells it at once
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:@"MovieEnded" object:[NSValue valueWithPointer:ctx]];
    });
}

- (void)endNote:(NSNotification *)note
{
    if (_presenter != NULL && [[note object] pointerValue] == _presenter)
        [self movieEnded];
}

- (void)shut
{
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [_timer invalidate];
    _timer = nil;
    // the movie's threads use the presenter, so it goes first
    if (_movie != NULL) {
        unsigned long shown, dropped;

        PDMovieGetCounts(_movie, &shown, &dropped);
        fprintf(stderr, "Video Player: %lu pictures shown, %lu left out, by the %s%s\n", shown, dropped, PDMovieHardware(_movie) ? "chip" : "processor",
                PDMovieOnLayer(_movie) ? ", on its layer" : "");
        PDMovieClose(_movie);
    }
    _movie = NULL;
    [self dropBar];
    if (_presenter != NULL)
        _windowServerDestroyFramePresenter(_presenter);
    if (_surface != NULL)
        _windowServerDestroySubsurface(_surface, _sub);
    _presenter = _surface = _sub = NULL;
}

- (BOOL)openPath:(NSString *)path
{
    PDMovieOutput out = { NULL, movieAcquire, movieCommit, movieCancel, movieEnd };
    char why[160] = "";

    [self shut];
    [_path release];
    _path = [path copy];
    [_error release];
    _error = nil;
    memset(&_info, 0, sizeof(_info));
    _surface = _windowServerCreateSurface();
    _presenter = _surface != NULL ? _windowServerCreateFramePresenter(_surface) : NULL;
    out.ctx = _presenter;
    if (_presenter != NULL)
        _movie = PDMovieOpen([path fileSystemRepresentation], &out, why, sizeof(why));
    [self setNeedsDisplay:YES];
    if (_movie == NULL) {
        fprintf(stderr, "Video Player: cannot play the file: %s\n", why[0] ? why : "no surface for the picture");
        _error = [NSLocalizedString(@"This file cannot be played.", @"") copy];
        [self shut];
        return NO;
    }
    PDMovieGetInfo(_movie, &_info);
    PDMovieSetVolume(_movie, _muted ? 0 : _volume);
    PDMovieSetLoop(_movie, _loop);
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(endNote:) name:@"MovieEnded" object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(keyNote:) name:NSWindowDidBecomeKeyNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(keyNote:) name:NSWindowDidResignKeyNotification object:nil];
    [self attach];
    _timer = [NSTimer timerWithTimeInterval:.25 target:self selector:@selector(tick:) userInfo:nil repeats:YES];
    [[NSRunLoop currentRunLoop] addTimer:_timer forMode:NSRunLoopCommonModes];
    PDMoviePlay(_movie);
    [self wake];
    return YES;
}

- (double)shownTime
{
    return _dragging == PartScrub ? _dragTime : _movie != NULL ? PDMovieTime(_movie) : 0;
}

- (void)tick:(NSTimer *)timer
{
    [self attach];
    if (PDMoviePlaying(_movie))
        _paused = 0;
    else if (_paused == 0)
        _paused = [NSDate timeIntervalSinceReferenceDate];
    if (_full)
        [self placeLayer];
    if (_full && _barShown && _dragging == PartNone && PDMoviePlaying(_movie) &&
        [NSDate timeIntervalSinceReferenceDate] - _lastMove > HIDE_AFTER) {
        [self dropBar];
        [NSCursor setHiddenUntilMouseMoves:YES];
    }
    [self refresh];
}

// draws the controls again when what they show has changed: the second, the slider's pixel, a state
- (void)refresh
{
    double t = [self shownTime];
    int px = _info.duration > 0 ? (int)(t / _info.duration * NSWidth(_scrubRect)) : 0;
    NSString *state = [NSString stringWithFormat:@"%ld %d %d %d %d %.2f %d", (long)t, px, _movie != NULL && PDMoviePlaying(_movie),
                       _movie != NULL && PDMovieHardware(_movie), _full && _barShown, _muted ? 0 : _volume, (int)NSWidth([self bounds])];

    if ([state isEqualToString:_shownState])
        return;
    [_shownState release];
    _shownState = [state copy];
    if (_full) {
        if (_barShown)
            [self drawFloating];
        return;
    }
    NSRect bar = [self barRect];
    bar.size.height += PD_STATUS_H;
    [self setNeedsDisplayInRect:bar];
}

// the pointer moved or a key was used: the floating controls come up and stay for a while
- (void)wake
{
    _lastMove = [NSDate timeIntervalSinceReferenceDate];
    if (_full && !_barShown && _movie != NULL) {
        _barShown = YES;
        [self drawFloating];
    }
}

// ---- drawing

- (NSRect)button:(NSRect)r glyph:(NSString *)name flat:(BOOL)flat
{
    NSColor *ink = _movie != NULL ? PDFixed(0xe6e6e6) : PDFixed(0x6a6a6c);
    CGFloat x = floor(NSMidX(r) - 8), y = floor(NSMidY(r) - 8);
    NSBezierPath *p = [NSBezierPath bezierPath];

    if (!flat)
        PDFillRounded(r, 6, PDFixed(0x3a3a3c));
    if ([name isEqualToString:@"play"] || [name isEqualToString:@"pause"]) {
        PDDrawGlyph(name, NSMakeRect(x, y, 16, 16), ink);
        return r;
    }
    [ink set];
    if ([name isEqualToString:@"back10"] || [name isEqualToString:@"ahead10"]) {
        CGFloat d = [name isEqualToString:@"back10"] ? 1 : -1, x0 = d > 0 ? x : x + 16;

        for (int i = 0; i < 2; i++) {
            [p moveToPoint:NSMakePoint(x0 + d * (1 + 7 * i), y + 8)];
            [p lineToPoint:NSMakePoint(x0 + d * (8 + 7 * i), y + 3)];
            [p lineToPoint:NSMakePoint(x0 + d * (8 + 7 * i), y + 13)];
            [p closePath];
        }
        [p fill];
    } else if ([name isEqualToString:@"full"] || [name isEqualToString:@"window"]) {
        // four corners, pointing out to go to full screen and in to come back
        CGFloat a = [name isEqualToString:@"full"] ? 2 : 6, b = [name isEqualToString:@"full"] ? 6 : 2;

        for (int i = 0; i < 4; i++) {
            CGFloat sx = i & 1 ? -1 : 1, sy = i & 2 ? -1 : 1, cx = i & 1 ? x + 16 : x, cy = i & 2 ? y + 16 : y;

            [p moveToPoint:NSMakePoint(cx + sx * a, cy + sy * b)];
            [p lineToPoint:NSMakePoint(cx + sx * a, cy + sy * a)];
            [p lineToPoint:NSMakePoint(cx + sx * b, cy + sy * a)];
        }
        [p setLineWidth:1.6];
        [p stroke];
    } else {
        // the speaker, with its waves or a cross
        [p moveToPoint:NSMakePoint(x + 1, y + 6)];
        [p lineToPoint:NSMakePoint(x + 4, y + 6)];
        [p lineToPoint:NSMakePoint(x + 8, y + 2)];
        [p lineToPoint:NSMakePoint(x + 8, y + 14)];
        [p lineToPoint:NSMakePoint(x + 4, y + 10)];
        [p lineToPoint:NSMakePoint(x + 1, y + 10)];
        [p closePath];
        [p fill];
        p = [NSBezierPath bezierPath];
        if ([name isEqualToString:@"muted"]) {
            [p moveToPoint:NSMakePoint(x + 10.5, y + 5.5)];
            [p lineToPoint:NSMakePoint(x + 15, y + 10.5)];
            [p moveToPoint:NSMakePoint(x + 15, y + 5.5)];
            [p lineToPoint:NSMakePoint(x + 10.5, y + 10.5)];
        } else {
            [p moveToPoint:NSMakePoint(x + 10, y + 5)];
            [p curveToPoint:NSMakePoint(x + 10, y + 11) controlPoint1:NSMakePoint(x + 12.5, y + 6.5) controlPoint2:NSMakePoint(x + 12.5, y + 9.5)];
            [p moveToPoint:NSMakePoint(x + 12, y + 3)];
            [p curveToPoint:NSMakePoint(x + 12, y + 13) controlPoint1:NSMakePoint(x + 16, y + 6) controlPoint2:NSMakePoint(x + 16, y + 10)];
        }
        [p setLineWidth:1.3];
        [p stroke];
    }
    return r;
}

- (void)slider:(NSRect)r at:(double)part color:(NSColor *)color
{
    CGFloat y = floor(NSMidY(r)) - 2, w = NSWidth(r) * MAX(0, MIN(1, part));

    PDFillRounded(NSMakeRect(NSMinX(r), y, NSWidth(r), 4), 2, PDFixed(0x4a4a4c));
    if (_movie == NULL)
        return;
    if (w >= 4)
        PDFillRounded(NSMakeRect(NSMinX(r), y, w, 4), 2, color);
    PDFillRounded(NSMakeRect(floor(NSMinX(r) + w) - 7, y - 5, 14, 14), 7, PDFixed(0xf4f4f4));
}

// the controls in a rect, the same row under the stage and floating. Too narrow a row leaves the volume out
- (void)drawControlsIn:(NSRect)bar
{
    NSDictionary *a = PDText(PDFont(@"Inter-Regular", 12), PDFixed(0xa9a9a9));
    double t = [self shownTime];
    NSString *now = clockText(t), *all = _info.duration > 0 ? clockText(_info.duration) : @"";
    // as wide as the longest time, so the slider does not move while it plays
    CGFloat tw = ceil([[clockText(MAX(_info.duration, t)) stringByReplacingOccurrencesOfString:@"1" withString:@"0"] sizeWithAttributes:a].width);
    CGFloat th = [@"0" sizeWithAttributes:a].height, ty = floor(NSMidY(bar) - th / 2), by = floor(NSMidY(bar) - 14);
    CGFloat x = NSMinX(bar) + 14, right = NSMaxX(bar) - 14 - 32;
    BOOL playing = _movie != NULL && PDMoviePlaying(_movie), wide = NSWidth(bar) >= 520;

    _backRect = [self button:NSMakeRect(x, by, 32, 28) glyph:@"back10" flat:_full];
    _playRect = [self button:NSMakeRect(x + 44, by, 32, 28) glyph:playing ? @"pause" : @"play" flat:_full];
    _aheadRect = [self button:NSMakeRect(x + 88, by, 32, 28) glyph:@"ahead10" flat:_full];
    x += 132;
    [now drawAtPoint:NSMakePoint(x + tw - ceil([now sizeWithAttributes:a].width), ty) withAttributes:a];
    x += tw + 14;

    _fullRect = [self button:NSMakeRect(right, by, 32, 28) glyph:_full ? @"window" : @"full" flat:_full];
    right -= 14;
    if (wide) {
        _volumeRect = NSMakeRect(right - 74, NSMidY(bar) - 10, 74, 20);
        [self slider:_volumeRect at:_muted ? 0 : _volume color:PDFixed(0xbbbbbb)];
        _speakerRect = [self button:NSMakeRect(right - 74 - 34, by, 24, 28) glyph:_muted || _volume <= 0 ? @"muted" : @"speaker" flat:YES];
        right = NSMinX(_speakerRect) - 8;
    } else
        _volumeRect = _speakerRect = NSZeroRect;
    [all drawAtPoint:NSMakePoint(right - tw, ty) withAttributes:a];
    right -= tw + 14;
    _scrubRect = NSMakeRect(x, NSMidY(bar) - 10, MAX(20, right - x), 20);
    [self slider:_scrubRect at:_info.duration > 0 ? t / _info.duration : 0 color:PDFixed(0x3b82f6)];
}

// the floating controls, drawn into the child above the picture
- (void)drawFloating
{
    NSRect bar = [self barRect];
    int w = (int)NSWidth(bar), h = (int)NSHeight(bar), pitch = 0;
    void *pixels;
    CGColorSpaceRef space;
    CGContextRef cg;

    if (_barSurface == NULL) {
        NSPoint at = [self originInWindow:bar];

        _barSurface = _windowServerCreateSurface();
        _barPresenter = _barSurface != NULL ? _windowServerCreateFramePresenter(_barSurface) : NULL;
        // the newest child is the topmost, the picture's was there before
        _barSub = _barPresenter != NULL ? _windowServerAttachSubsurface((int)[[self window] windowNumber], _barSurface, (int)at.x, (int)at.y) : NULL;
        if (_barSub == NULL) {
            [self dropBar];
            return;
        }
    }
    _floating = bar;
    pixels = _windowServerAcquireFrame(_barPresenter, w, h, &pitch);
    if (pixels == NULL) {
        // every frame is still in use, the next tick draws it
        [_shownState release];
        _shownState = nil;
        return;
    }
    memset(pixels, 0, (size_t)pitch * h);
    space = CGColorSpaceCreateDeviceRGB();
    cg = CGBitmapContextCreate(pixels, w, h, 8, pitch, space, kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(space);
    if (cg == NULL) {
        _windowServerCancelFrame(_barPresenter, pixels);
        return;
    }
    // drawn at the view's own coordinates, so the clicks find the controls where they show
    CGContextTranslateCTM(cg, 0, h);
    CGContextScaleCTM(cg, 1, -1);
    CGContextTranslateCTM(cg, -NSMinX(bar), -NSMinY(bar));
    [NSGraphicsContext saveGraphicsState];
    [NSGraphicsContext setCurrentContext:[NSGraphicsContext graphicsContextWithGraphicsPort:cg flipped:YES]];
    PDFillRounded(bar, 10, PDAlpha(PDFixed(0x19191a), .8));
    [self drawControlsIn:bar];
    [NSGraphicsContext restoreGraphicsState];
    CGContextFlush(cg);
    CGContextRelease(cg);
    NSPoint at = [self originOnScreen:bar];
    PDMovieSetBar(_movie, pixels, pitch, (int)at.x, (int)at.y, w, h);
    if (_windowServerCommitFrame(_barPresenter, pixels, w, h) != 0)
        _windowServerCancelFrame(_barPresenter, pixels);
}

- (void)drawRect:(NSRect)dirty
{
    NSRect b = [self bounds], stage = [self stageRect], bar = [self barRect];

    if (_full) {
        [[NSColor blackColor] setFill];
        NSRectFill(b);
        return;
    }
    [[NSBezierPath bezierPathWithRoundedRect:b xRadius:8 yRadius:8] addClip];
    if (NSMinY(dirty) <= PD_TOOLBAR_H) {
        for (int row = 0; row < PD_TOOLBAR_H; row++) {
            [[NSColor colorWithCalibratedWhite:(0x3b - 9.0 * row / (PD_TOOLBAR_H - 1)) / 255.0 alpha:1] setFill];
            NSRectFill(NSMakeRect(0, row, NSWidth(b), 1));
        }
        [PDFixed(0x1c1c1c) setFill];
        NSRectFill(NSMakeRect(0, PD_TOOLBAR_H, NSWidth(b), 1));
        PDDrawTitle(_path != nil ? [_path lastPathComponent] : NSLocalizedString(@"Video Player", @""),
                    _path != nil ? [[_path stringByDeletingLastPathComponent] stringByAbbreviatingWithTildeInPath] : nil,
                    NSMakePoint(PD_LIGHTS_W, PD_TOOLBAR_H / 2), NSWidth(b) - PD_LIGHTS_W - 20, YES);
    }
    if (NSIntersectsRect(dirty, stage)) {
        [[NSColor blackColor] setFill];
        NSRectFill(stage);
        // text only where no picture will cover it
        NSString *text = _error != nil ? _error : _movie == NULL ? NSLocalizedString(@"Click to choose a video", @"")
                       : _info.hasVideo ? nil : NSLocalizedString(@"This file has only sound", @"");
        if (text != nil) {
            NSDictionary *a = PDText(PDFont(@"Inter-Regular", 14), PDFixed(0x9a9a9a));
            NSSize sz = [text sizeWithAttributes:a];

            [text drawAtPoint:NSMakePoint(floor(NSMidX(stage) - sz.width / 2), floor(NSMidY(stage) - sz.height / 2)) withAttributes:a];
        }
    }
    if (NSMaxY(dirty) < NSMinY(bar))
        return;
    [PDFixed(0x19191a) setFill];
    NSRectFill(NSMakeRect(0, NSMinY(bar), NSWidth(b), NSHeight(b) - NSMinY(bar)));
    [self drawControlsIn:bar];
    if (_movie != NULL) {
        NSDictionary *a = PDText(PDFont(@"Inter-Regular", 11), PDFixed(0x8a8a8a));
        CGFloat y = NSHeight(b) - PD_STATUS_H + 5;
        NSString *left = !_info.hasVideo ? [NSString stringWithUTF8String:_info.codec]
                       : _info.fps > 0 ? [NSString stringWithFormat:NSLocalizedString(@"%d × %d   %s   %.0f fps", @""), _info.width, _info.height, _info.codec, _info.fps]
                                       : [NSString stringWithFormat:@"%d × %d   %s", _info.width, _info.height, _info.codec];
        NSString *right = !_info.hasVideo ? @"" : PDMovieHardware(_movie) ? NSLocalizedString(@"Decoded by the video chip", @"") : NSLocalizedString(@"Decoded by the processor", @"");

        [left drawAtPoint:NSMakePoint(12, y) withAttributes:a];
        [right drawAtPoint:NSMakePoint(NSWidth(b) - 12 - [right sizeWithAttributes:a].width, y) withAttributes:a];
    }
}

// ---- the mouse and the keys

- (void)dragTo:(NSPoint)p
{
    if (_dragging == PartScrub) {
        _dragTime = MAX(0, MIN(1, (p.x - NSMinX(_scrubRect)) / NSWidth(_scrubRect))) * _info.duration;
        // the picture follows the handle
        PDMovieSeek(_movie, _dragTime);
    } else if (_dragging == PartVolume)
        [self setVolume:MAX(0, MIN(1, (p.x - NSMinX(_volumeRect)) / NSWidth(_volumeRect)))];
    [self refresh];
}

- (void)mouseDown:(NSEvent *)event
{
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];

    if (!_full && p.y < PD_TOOLBAR_H) {
        [[self window] performWindowDragWithEvent:event];
        return;
    }
    if (_movie == NULL) {
        if (NSPointInRect(p, [self stageRect]))
            [NSApp sendAction:@selector(openMovie:) to:nil from:self];
        return;
    }
    // hidden controls take no clicks, the first one brings them up
    BOOL controls = NSPointInRect(p, [self barRect]) && (!_full || _barShown);
    [self wake];
    if (!controls) {
        if (NSPointInRect(p, [self stageRect])) {
            // the first click of a double one has already switched, so the second switches back
            [self togglePlay:nil];
            if ([event clickCount] == 2)
                [self toggleFull:nil];
        }
        return;
    }
    if (NSPointInRect(p, _backRect))
        [self jumpBack:nil];
    else if (NSPointInRect(p, _playRect))
        [self togglePlay:nil];
    else if (NSPointInRect(p, _aheadRect))
        [self jumpAhead:nil];
    else if (NSPointInRect(p, _speakerRect))
        [self toggleMute:nil];
    else if (NSPointInRect(p, _fullRect))
        [self toggleFull:nil];
    else if (NSPointInRect(p, NSInsetRect(_volumeRect, -6, 0))) {
        _dragging = PartVolume;
        [self dragTo:p];
    } else if (_info.duration > 0 && NSPointInRect(p, NSInsetRect(_scrubRect, -6, 0))) {
        _resume = PDMoviePlaying(_movie);
        PDMoviePause(_movie);
        _dragging = PartScrub;
        [self dragTo:p];
    }
}

- (void)mouseDragged:(NSEvent *)event
{
    [self wake];
    if (_dragging != PartNone)
        [self dragTo:[self convertPoint:[event locationInWindow] fromView:nil]];
}

- (void)mouseUp:(NSEvent *)event
{
    int was = _dragging;

    _dragging = PartNone;
    if (was == PartScrub && _resume)
        PDMoviePlay(_movie);
    if (was == PartVolume)
        [[NSUserDefaults standardUserDefaults] setFloat:_volume forKey:@"Volume"];
    [self refresh];
}

- (void)mouseMoved:(NSEvent *)event
{
    [self wake];
}

- (void)scrollWheel:(NSEvent *)event
{
    [self wake];
    if ([event deltaY] != 0)
        [event deltaY] > 0 ? [self volumeUp:nil] : [self volumeDown:nil];
}

- (void)keyDown:(NSEvent *)event
{
    NSString *s = [[event charactersIgnoringModifiers] lowercaseString];
    unichar c = [s length] ? [s characterAtIndex:0] : 0;

    if (c == 0x1b && _full) {
        [self toggleFull:nil];
        return;
    }
    // a held key repeats a jump or the volume, not a switch
    if ([event isARepeat] && (c == ' ' || c == 'm' || c == 'l' || c == 'f'))
        return;
    switch (c) {
    case ' ': [self togglePlay:nil]; break;
    case 'm': [self toggleMute:nil]; break;
    case 'l': [self toggleLoop:nil]; break;
    case 'f': [self toggleFull:nil]; break;
    case NSLeftArrowFunctionKey: [self jumpBack:nil]; break;
    case NSRightArrowFunctionKey: [self jumpAhead:nil]; break;
    case NSUpArrowFunctionKey: [self volumeUp:nil]; break;
    case NSDownArrowFunctionKey: [self volumeDown:nil]; break;
    default: [super keyDown:event]; break;
    }
}

// ---- the actions, from the menus, the keys and the controls

- (IBAction)togglePlay:(id)sender
{
    if (_movie == NULL)
        return;
    PDMoviePlaying(_movie) ? PDMoviePause(_movie) : PDMoviePlay(_movie);
    [self wake];
    [self refresh];
}

- (void)jump:(double)by
{
    double t;

    if (_movie == NULL)
        return;
    t = MAX(0, PDMovieTime(_movie) + by);
    if (_info.duration > 0)
        t = MIN(t, _info.duration);
    PDMovieSeek(_movie, t);
    [self wake];
    [self refresh];
}

- (IBAction)jumpAhead:(id)sender
{
    [self jump:JUMP];
}

- (IBAction)jumpBack:(id)sender
{
    [self jump:-JUMP];
}

- (void)setVolume:(float)volume
{
    _volume = volume;
    _muted = NO;
    if (_movie != NULL)
        PDMovieSetVolume(_movie, _volume);
    [self wake];
    [self refresh];
}

- (IBAction)volumeUp:(id)sender
{
    [self setVolume:MIN(1, _volume + .1)];
    [[NSUserDefaults standardUserDefaults] setFloat:_volume forKey:@"Volume"];
}

- (IBAction)volumeDown:(id)sender
{
    [self setVolume:MAX(0, _volume - .1)];
    [[NSUserDefaults standardUserDefaults] setFloat:_volume forKey:@"Volume"];
}

- (IBAction)toggleMute:(id)sender
{
    _muted = !_muted;
    if (_movie != NULL)
        PDMovieSetVolume(_movie, _muted ? 0 : _volume);
    [self wake];
    [self refresh];
}

- (IBAction)toggleLoop:(id)sender
{
    _loop = !_loop;
    if (_movie != NULL)
        PDMovieSetLoop(_movie, _loop);
}

- (IBAction)toggleFull:(id)sender
{
    if (_movie == NULL && !_full)
        return;
    [self dropBar];
    _full = !_full;
    _picture = NSZeroRect;
    [[self window] toggleFullScreen:nil];
    [self placePicture];
    [self setNeedsDisplay:YES];
    if (!_full)
        [NSCursor setHiddenUntilMouseMoves:NO];
    [self wake];
}

- (BOOL)validateMenuItem:(NSMenuItem *)item
{
    SEL a = [item action];

    if (a == @selector(toggleMute:))
        [item setState:_muted ? NSOnState : NSOffState];
    else if (a == @selector(toggleLoop:)) {
        [item setState:_loop ? NSOnState : NSOffState];
        return YES;
    }
    return _movie != NULL;
}

@end

@interface PlayerController : NSObject {
    NSMutableArray *_windows;
}
- (IBAction)openMovie:(id)sender;
@end

@implementation PlayerController

- (void)plainKey:(unichar)key item:(NSMenuItem *)item
{
    [item setKeyEquivalent:[NSString stringWithCharacters:&key length:1]];
    [item setKeyEquivalentModifierMask:0];
}

- (void)buildMenu
{
    NSMenu *windowMenu;
    NSMenu *main = PDStandardMenus(NSLocalizedString(@"Video Player", @""), &windowMenu);
    NSMenu *file = PDAddMenu(main, NSLocalizedString(@"File", @""));
    NSMenu *play = PDAddMenu(main, NSLocalizedString(@"Playback", @""));
    NSMenu *view = PDAddMenu(main, NSLocalizedString(@"View", @""));

    PDAddItem(file, NSLocalizedString(@"Open…", @""), @selector(openMovie:), @"o", 0);
    [file addItem:[NSMenuItem separatorItem]];
    PDAddItem(file, NSLocalizedString(@"Close", @""), @selector(performClose:), @"w", 0);
    [self plainKey:' ' item:PDAddItem(play, NSLocalizedString(@"Play / Pause", @""), @selector(togglePlay:), @"", 0)];
    [self plainKey:NSRightArrowFunctionKey item:PDAddItem(play, NSLocalizedString(@"Forward 10 Seconds", @""), @selector(jumpAhead:), @"", 0)];
    [self plainKey:NSLeftArrowFunctionKey item:PDAddItem(play, NSLocalizedString(@"Back 10 Seconds", @""), @selector(jumpBack:), @"", 0)];
    [play addItem:[NSMenuItem separatorItem]];
    [self plainKey:NSUpArrowFunctionKey item:PDAddItem(play, NSLocalizedString(@"Volume Up", @""), @selector(volumeUp:), @"", 0)];
    [self plainKey:NSDownArrowFunctionKey item:PDAddItem(play, NSLocalizedString(@"Volume Down", @""), @selector(volumeDown:), @"", 0)];
    [self plainKey:'m' item:PDAddItem(play, NSLocalizedString(@"Mute", @""), @selector(toggleMute:), @"", 0)];
    [play addItem:[NSMenuItem separatorItem]];
    [self plainKey:'l' item:PDAddItem(play, NSLocalizedString(@"Repeat", @""), @selector(toggleLoop:), @"", 0)];
    [self plainKey:'f' item:PDAddItem(view, NSLocalizedString(@"Full Screen", @""), @selector(toggleFull:), @"", 0)];
    [PDAddItem(main, NSLocalizedString(@"Window", @""), NULL, @"", 0) setSubmenu:windowMenu];
    [NSApp setMainMenu:main];
}

- (MovieView *)viewOf:(NSWindow *)w
{
    return [[w contentView] isKindOfClass:[MovieView class]] ? (MovieView *)[w contentView] : nil;
}

- (void)openPath:(NSString *)path
{
    MovieView *v = [self viewOf:[NSApp keyWindow]];
    NSWindow *w = [v window];

    // an empty window takes the movie, one that plays keeps its own
    if (v == nil || (path != nil && [v path] != nil)) {
        w = PDMakeWindow(NSMakeSize(760, 540), NSMakeSize(420, 300), 24.0 * [_windows count], self);
        v = [[[MovieView alloc] initWithFrame:[[w contentView] bounds]] autorelease];
        [w setContentView:v];
        [w setAcceptsMouseMovedEvents:YES];
        [_windows addObject:w];
        [w makeKeyAndOrderFront:nil];
        [w makeFirstResponder:v];
    }
    if (path != nil)
        [v openPath:path];
}

- (IBAction)openMovie:(id)sender
{
    NSOpenPanel *panel = [NSOpenPanel openPanel];

    [panel setAllowedFileTypes:movieTypes()];
    [panel setAllowsMultipleSelection:NO];
    if ([panel runModal] == NSModalResponseOK && [[panel URLs] count] > 0)
        [self openPath:[[[panel URLs] objectAtIndex:0] path]];
}

- (BOOL)application:(NSApplication *)app openFile:(NSString *)path
{
    [self openPath:path];
    return YES;
}

- (void)windowWillClose:(NSNotification *)note
{
    NSWindow *w = [note object];

    // the threads that draw into the window stop before it goes
    [[self viewOf:w] shut];
    [[w retain] autorelease];
    [_windows removeObject:w];
    if ([_windows count] == 0)
        [NSApp terminate:self];
}

- (void)applicationWillTerminate:(NSNotification *)note
{
    for (NSWindow *w in _windows)
        [[self viewOf:w] shut];
}

- (void)applicationDidFinishLaunching:(NSNotification *)note
{
    NSArray *args = [[NSProcessInfo processInfo] arguments];
    NSUInteger opened = 0;

    if (_windows == nil)
        _windows = [[NSMutableArray alloc] init];
    [self buildMenu];
    for (NSUInteger i = 1; i < [args count]; i++) {
        if ([args[i] hasPrefix:@"-"])
            continue;
        [self openPath:args[i]];
        opened++;
    }
    if (opened == 0 && [_windows count] == 0)
        [self openPath:nil];
}

@end

int main(int argc, const char *argv[])
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSApplication *app = [NSApplication sharedApplication];
    PlayerController *controller = [[PlayerController alloc] init];

    [app setDelegate:controller];
    [app run];
    [controller release];
    [pool release];
    return 0;
}
