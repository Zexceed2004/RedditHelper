// Location spoofing (replaces vgkon9.dylib): reports a fixed coordinate to Reddit and offers a map picker.
#import <UIKit/UIKit.h>
#import <CoreLocation/CoreLocation.h>
#import <MapKit/MapKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import "RHCommon.h"

BOOL RHLocationSpoofActive(void) {
    if (!RHPrefBool(RHK_LOC_ON)) return NO;
    double lat = RHPrefDouble(RHK_LOC_LAT), lon = RHPrefDouble(RHK_LOC_LON);
    return (fabs(lat) > 0.00001 || fabs(lon) > 0.00001) && fabs(lat) <= 90 && fabs(lon) <= 180;
}

static CLLocation *RHFakeLocation(void) {
    CLLocationCoordinate2D c = CLLocationCoordinate2DMake(RHPrefDouble(RHK_LOC_LAT), RHPrefDouble(RHK_LOC_LON));
    return [[CLLocation alloc] initWithCoordinate:c altitude:12 horizontalAccuracy:5 verticalAccuracy:5 course:-1 speed:0 timestamp:[NSDate date]];
}

static NSMutableSet *gPatchedLocDelegates;

static void RHPatchLocationDelegate(id d) {
    if (!d) return;
    Class c = object_getClass(d);
    NSString *cn = NSStringFromClass(c);
    @synchronized ([NSObject class]) {
        if (!gPatchedLocDelegates) gPatchedLocDelegates = [NSMutableSet set];
        if ([gPatchedLocDelegates containsObject:cn]) return;
        [gPatchedLocDelegates addObject:cn];
    }
    SEL s1 = @selector(locationManager:didUpdateLocations:);
    Method m1 = class_getInstanceMethod(c, s1);
    if (m1) {
        IMP orig = method_getImplementation(m1);
        IMP repl = imp_implementationWithBlock(^(id slf, CLLocationManager *mgr, NSArray *locs) {
            if (RHLocationSpoofActive()) locs = @[RHFakeLocation()];
            ((void (*)(id, SEL, id, id))orig)(slf, s1, mgr, locs);
        });
        class_replaceMethod(c, s1, repl, method_getTypeEncoding(m1));
    }
    SEL s2 = @selector(locationManager:didUpdateToLocation:fromLocation:);
    Method m2 = class_getInstanceMethod(c, s2);
    if (m2) {
        IMP orig = method_getImplementation(m2);
        IMP repl = imp_implementationWithBlock(^(id slf, CLLocationManager *mgr, CLLocation *to, CLLocation *from) {
            if (RHLocationSpoofActive()) to = RHFakeLocation();
            ((void (*)(id, SEL, id, id, id))orig)(slf, s2, mgr, to, from);
        });
        class_replaceMethod(c, s2, repl, method_getTypeEncoding(m2));
    }
    RHLog(@"location: patched delegate %@", cn);
}

static void RHPushFakeLocation(CLLocationManager *mgr) {
    if (!RHLocationSpoofActive()) return;
    __weak CLLocationManager *w = mgr;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        CLLocationManager *m = w;
        id<CLLocationManagerDelegate> d = m.delegate;
        if (m && RHLocationSpoofActive() && [d respondsToSelector:@selector(locationManager:didUpdateLocations:)])
            [d locationManager:m didUpdateLocations:@[RHFakeLocation()]];
    });
}

%hook CLLocationManager
- (CLLocation *)location {
    return RHLocationSpoofActive() ? RHFakeLocation() : %orig;
}
- (void)setDelegate:(id<CLLocationManagerDelegate>)delegate {
    %orig;
    RHPatchLocationDelegate(delegate);
}
- (void)startUpdatingLocation {
    %orig;
    RHPushFakeLocation(self);
}
- (void)requestLocation {
    %orig;
    RHPushFakeLocation(self);
}
%end

// ---------------------------------------------------------------- map picker
@interface RHMapPickerVC : UIViewController <MKMapViewDelegate, UITextFieldDelegate>
@property (nonatomic, strong) MKMapView *map;
@property (nonatomic, strong) UITextField *latField;
@property (nonatomic, strong) UITextField *lonField;
@property (nonatomic, strong) UILabel *status;
@property (nonatomic, strong) MKPointAnnotation *pin;
@end

@implementation RHMapPickerVC

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Fake location";
    self.view.backgroundColor = [UIColor systemBackgroundColor];
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel target:self action:@selector(close)];

    self.map = [[MKMapView alloc] init];
    self.map.delegate = self;
    self.map.translatesAutoresizingMaskIntoConstraints = NO;
    [self.map addGestureRecognizer:[[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(mapPress:)]];

    self.latField = [self field:@"Latitude"];
    self.lonField = [self field:@"Longitude"];
    self.status = [[UILabel alloc] init];
    self.status.font = [UIFont systemFontOfSize:13];
    self.status.textColor = [UIColor secondaryLabelColor];
    self.status.numberOfLines = 2;
    self.status.text = @"Long-press the map to drop a pin, or type coordinates.";

    UIButton *apply = [self button:@"Apply" color:[UIColor systemBlueColor] action:@selector(apply)];
    UIButton *stop = [self button:@"Stop spoofing" color:[UIColor systemRedColor] action:@selector(stop)];
    UIStackView *fields = [[UIStackView alloc] initWithArrangedSubviews:@[self.latField, self.lonField]];
    fields.spacing = 10; fields.distribution = UIStackViewDistributionFillEqually;
    UIStackView *buttons = [[UIStackView alloc] initWithArrangedSubviews:@[apply, stop]];
    buttons.spacing = 10; buttons.distribution = UIStackViewDistributionFillEqually;
    UIStackView *panel = [[UIStackView alloc] initWithArrangedSubviews:@[self.status, fields, buttons]];
    panel.axis = UILayoutConstraintAxisVertical; panel.spacing = 10;
    panel.translatesAutoresizingMaskIntoConstraints = NO;

    [self.view addSubview:self.map];
    [self.view addSubview:panel];
    UILayoutGuide *g = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [self.map.topAnchor constraintEqualToAnchor:g.topAnchor],
        [self.map.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.map.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [panel.topAnchor constraintEqualToAnchor:self.map.bottomAnchor constant:10],
        [panel.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:16],
        [panel.trailingAnchor constraintEqualToAnchor:g.trailingAnchor constant:-16],
        [panel.bottomAnchor constraintEqualToAnchor:g.bottomAnchor constant:-10],
        [self.map.heightAnchor constraintGreaterThanOrEqualToConstant:200],
    ]];

    double lat = RHPrefDouble(RHK_LOC_LAT), lon = RHPrefDouble(RHK_LOC_LON);
    if (fabs(lat) > 0.00001 || fabs(lon) > 0.00001) [self placePin:CLLocationCoordinate2DMake(lat, lon) recenter:YES];
    [self refreshStatus];
}

- (UITextField *)field:(NSString *)ph {
    UITextField *f = [[UITextField alloc] init];
    f.placeholder = ph;
    f.borderStyle = UITextBorderStyleRoundedRect;
    f.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
    f.delegate = self;
    return f;
}

- (UIButton *)button:(NSString *)t color:(UIColor *)c action:(SEL)a {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    [b setTitle:t forState:UIControlStateNormal];
    [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    b.backgroundColor = c;
    b.layer.cornerRadius = 9;
    b.titleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
    [b addTarget:self action:a forControlEvents:UIControlEventTouchUpInside];
    [b.heightAnchor constraintEqualToConstant:42].active = YES;
    return b;
}

- (BOOL)textFieldShouldReturn:(UITextField *)tf { [tf resignFirstResponder]; return YES; }

- (void)placePin:(CLLocationCoordinate2D)c recenter:(BOOL)recenter {
    if (self.pin) [self.map removeAnnotation:self.pin];
    self.pin = [[MKPointAnnotation alloc] init];
    self.pin.coordinate = c;
    [self.map addAnnotation:self.pin];
    self.latField.text = [NSString stringWithFormat:@"%.6f", c.latitude];
    self.lonField.text = [NSString stringWithFormat:@"%.6f", c.longitude];
    if (recenter) [self.map setRegion:MKCoordinateRegionMakeWithDistance(c, 4000, 4000) animated:NO];
}

- (void)mapPress:(UILongPressGestureRecognizer *)g {
    if (g.state != UIGestureRecognizerStateBegan) return;
    CLLocationCoordinate2D c = [self.map convertPoint:[g locationInView:self.map] toCoordinateFromView:self.map];
    [self placePin:c recenter:NO];
}

- (void)refreshStatus {
    self.status.text = RHLocationSpoofActive()
        ? [NSString stringWithFormat:@"Spoofing is ON: %.5f, %.5f", RHPrefDouble(RHK_LOC_LAT), RHPrefDouble(RHK_LOC_LON)]
        : @"Spoofing is OFF. Long-press the map to drop a pin, or type coordinates.";
}

- (void)apply {
    [self.view endEditing:YES];
    double lat = [self.latField.text doubleValue], lon = [self.lonField.text doubleValue];
    if (fabs(lat) > 90 || fabs(lon) > 180 || (fabs(lat) < 0.00001 && fabs(lon) < 0.00001)) {
        self.status.text = @"Enter a valid latitude (-90…90) and longitude (-180…180).";
        return;
    }
    RHPrefSetDouble(RHK_LOC_LAT, lat);
    RHPrefSetDouble(RHK_LOC_LON, lon);
    RHPrefSetBool(RHK_LOC_ON, YES);
    RHLog(@"location: spoofing %.5f,%.5f", lat, lon);
    [self refreshStatus];
    RHToast(@"Location spoofing on");
}

- (void)stop {
    RHPrefSetBool(RHK_LOC_ON, NO);
    [self refreshStatus];
    RHToast(@"Location spoofing off");
}

- (void)close { [self dismissViewControllerAnimated:YES completion:nil]; }

@end

void RHPresentMapPicker(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *top = RHTopViewController();
        if (!top) return;
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:[RHMapPickerVC new]];
        [top presentViewController:nav animated:YES completion:nil];
    });
}

void RHLocationInit(void) {}
