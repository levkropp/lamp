/* Test-only: the shipping movie window, driven by key events sent to that
   window alone, compared with the pixels its display layer reports showing. */
#import <AVFoundation/AVFoundation.h>
#import <AppKit/AppKit.h>
#import <objc/runtime.h>
extern int lamp_init(void),lamp_audio_init(void),lamp_movie_window(const char*,double);
extern void lamp_set_volume(float);extern float lamp_volume;
extern CVPixelBufferRef lamp_movie_picture;extern int64_t lamp_movie_time,lamp_movie_end;
extern unsigned lamp_movie_state;extern uint64_t lamp_movie_presented,lamp_movie_dropped,lamp_allocated_bytes;
#define CHECK(x) do{if(!(x)){fprintf(stderr,"window line %d stage %d: %s (state %u time %lld shown %llu)\n",__LINE__,stage,#x,lamp_movie_state,(long long)lamp_movie_time,(unsigned long long)lamp_movie_presented);exit(1);}}while(0)
static int stage,displayed,compared;static int64_t mark;static uint64_t shown;static double visible_w,visible_h;
static int index_of(CVPixelBufferRef b){CVPixelBufferLockBaseAddress(b,1);const unsigned char*p=CVPixelBufferGetBaseAddressOfPlane(b,0);size_t n=CVPixelBufferGetBytesPerRowOfPlane(b,0);int v=0,wide=CVPixelBufferGetPixelFormatType(b)>>24=='x';for(int i=0;i<16;i++)v|=(p[n*8+((i*16+8)<<wide)+wide]>128)<<i;CVPixelBufferUnlockBaseAddress(b,1);return v;}
static NSWindow*window(void){for(NSWindow*w in NSApp.windows)if([w.contentView isKindOfClass:NSClassFromString(@"LAMPMovieView")])return w;return nil;}
static void key(unsigned short code){NSWindow*w=window();CHECK(w);NSEvent*e=[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:w.windowNumber context:nil characters:@"" charactersIgnoringModifiers:@"" isARepeat:NO keyCode:code];[w.contentView keyDown:e];}
static void check_layer(void){
    AVSampleBufferDisplayLayer*l=(id)window().contentView.layer.sublayers.firstObject;CHECK([l isKindOfClass:AVSampleBufferDisplayLayer.class]);CHECK(l.status!=AVQueuedSampleBufferRenderingStatusFailed);
    /* macOS stops refreshing a fully covered window, so its pixels are old. */
    if(!(window().occlusionState&NSWindowOcclusionStateVisible))return;
    if(@available(macOS 14.4,*)){CVPixelBufferRef b=[l.sampleBufferRenderer copyDisplayedPixelBuffer];if(b){compared++;displayed=index_of(b);
        CHECK(lamp_movie_picture&&displayed==index_of(lamp_movie_picture));CVPixelBufferRelease(b);}}}
/* Never take the desktop user's focus: their keys must not reach the test. */
static void no_activation(id self,SEL sel,BOOL flag){(void)self;(void)sel;(void)flag;}
static void show_only(id self,SEL sel,id sender){(void)sel;(void)sender;NSRect r=NSScreen.mainScreen.visibleFrame;[self setFrameOrigin:NSMakePoint(r.origin.x+10,r.origin.y+10+(getpid()%6)*110)];[self orderFrontRegardless];}
static BOOL background_policy(id self,SEL sel,long policy){(void)self;(void)sel;(void)policy;return NO;}
static BOOL never_key(id self,SEL sel){(void)self;(void)sel;return NO;}
static int keys_from_outside;
int main(int argc,char**argv){@autoreleasepool{
    method_setImplementation(class_getInstanceMethod(NSApplication.class,@selector(activateIgnoringOtherApps:)),(IMP)no_activation);
    method_setImplementation(class_getInstanceMethod(NSWindow.class,@selector(makeKeyAndOrderFront:)),(IMP)show_only);
    [NSApplication.sharedApplication setActivationPolicy:NSApplicationActivationPolicyAccessory];
    method_setImplementation(class_getInstanceMethod(NSApplication.class,@selector(setActivationPolicy:)),(IMP)background_policy);
    method_setImplementation(class_getInstanceMethod(NSWindow.class,@selector(canBecomeKeyWindow)),(IMP)never_key);
    method_setImplementation(class_getInstanceMethod(NSWindow.class,@selector(canBecomeMainWindow)),(IMP)never_key);
    [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent*(NSEvent*e){keys_from_outside++;/* never the key itself */fprintf(stderr,"outside key: active %d window %ld own %ld stage %d\n",NSApp.isActive,(long)e.windowNumber,(long)window().windowNumber,stage);return nil;}];
    CHECK(argc==3&&lamp_init()&&!lamp_audio_init());lamp_set_volume(0);
    dispatch_source_t t=dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER,0,0,dispatch_get_main_queue());
    dispatch_source_set_timer(t,DISPATCH_TIME_NOW,300*NSEC_PER_MSEC,0);
    dispatch_source_set_event_handler(t,^{switch(stage++){
        case 0:break;
        case 1:CHECK(window()&&lamp_movie_state==1);visible_w=window().contentView.bounds.size.width;visible_h=window().contentView.bounds.size.height;break;
        case 2:CHECK(lamp_movie_presented>5);key(49);CHECK(lamp_movie_state==2);mark=lamp_movie_time;shown=lamp_movie_presented;break;
        case 3:CHECK(lamp_movie_time==mark&&lamp_movie_presented==shown);check_layer();key(47);key(47);CHECK(lamp_movie_presented==shown+2&&lamp_movie_state==2);break;
        case 4:check_layer();key(115);CHECK(lamp_movie_time==0);break;
        case 5:check_layer();CHECK(!compared||displayed==0);[window() setContentSize:NSMakeSize(visible_w*1.5,visible_h*1.5)];key(124);break;
        case 6:check_layer();key(46);CHECK(lamp_volume==1);key(46);CHECK(lamp_volume==0);key(123);key(49);CHECK(lamp_movie_state==1);break;
        case 7:CHECK(lamp_movie_state==1&&lamp_movie_time>0);shown=lamp_movie_presented;break;
        case 8:CHECK(lamp_movie_presented>shown);key(atoi(argv[2]));break;
        default:CHECK(!"the window did not close");}});
    dispatch_resume(t);
    int result=lamp_movie_window(argv[1],0);
    CHECK(result==0&&stage==9&&!lamp_allocated_bytes&&!lamp_movie_picture);
    printf("{\"stages\":%d,\"layer_pictures_compared\":%d,\"foreign_keys\":%d,\"width\":%.0f,\"height\":%.0f}\n",stage,compared,keys_from_outside,visible_w,visible_h);
    CHECK(lamp_movie_window("/nonexistent.mp4",0)==1);return 0;}}
