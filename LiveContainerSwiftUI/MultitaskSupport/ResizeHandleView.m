#import "ResizeHandleView.h"

@implementation ResizeHandleView
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    self.backgroundColor = UIColor.clearColor;
    self.opaque = NO;
    self.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleTopMargin;
    return self;
}
- (void)drawRect:(CGRect)rect {
    // v45: native-style curved arc instead of the triangle (Zoe).
    CGFloat inset = 7;
    CGFloat radius = 16;
    CGPoint center = CGPointMake(rect.size.width - inset,
                                 rect.size.height - inset);
    UIBezierPath *arc = [UIBezierPath bezierPathWithArcCenter:center
                                                       radius:radius
                                                   startAngle:M_PI
                                                     endAngle:M_PI * 1.5
                                                    clockwise:YES];
    arc.lineWidth = 3;
    arc.lineCapStyle = kCGLineCapRound;
    [[UIColor.labelColor colorWithAlphaComponent:0.55] setStroke];
    [arc stroke];
}
@end
