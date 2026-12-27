/* Test-only: the app's own shell (ui.s with its entry renamed), used through
   its buttons, timeline, keys and open handler. The files come from the
   environment: AppKit opens command-line arguments by itself. */
#import <AVFoundation/AVFoundation.h>
#import <AppKit/AppKit.h>
#import <objc/runtime.h>
extern int lamp_ui_main(int,char**);
extern void lamp_set_volume(float);extern CVPixelBufferRef lamp_movie_picture;
extern int64_t lamp_movie_time,lamp_movie_end;extern unsigned lamp_movie_state,lamp_state;extern uint64_t lamp_movie_presented,lamp_movie_dropped,lamp_allocated_bytes;
static int stage,compared,fake_fullscreen;static uint64_t shown;static int64_t mark;static NSSize small,movie_size;static IMP real_mask;
#define CHECK(x) do{if(!(x)){fprintf(stderr,"app line %d stage %d: %s (movie %u audio %u time %lld shown %llu)\n",__LINE__,stage,#x,lamp_movie_state,lamp_state,(long long)lamp_movie_time,(unsigned long long)lamp_movie_presented);exit(1);}}while(0)
static NSWindow*window(void){for(NSWindow*w in NSApp.windows)if([w.contentView isKindOfClass:NSClassFromString(@"LAMPView")])return w;return nil;}
static NSView*video(void){for(NSView*v in window().contentView.subviews)if([v.layer.sublayers.firstObject isKindOfClass:AVSampleBufferDisplayLayer.class])return v;return nil;}
static NSButton*button(NSString*t){for(NSView*v in window().contentView.subviews)if([v isKindOfClass:NSButton.class]&&[((NSButton*)v).title isEqual:t])return(NSButton*)v;return nil;}
static NSSlider*timeline(void){for(NSView*v in window().contentView.subviews)if([v isKindOfClass:NSSlider.class]&&v.frame.size.width>300)return(NSSlider*)v;return nil;}
static NSString*text(NSString*part){for(NSView*v in window().contentView.subviews)if([v isKindOfClass:NSTextField.class]&&!v.hidden&&[((NSTextField*)v).stringValue containsString:part])return((NSTextField*)v).stringValue;return nil;}
static int index_of(CVPixelBufferRef b){CVPixelBufferLockBaseAddress(b,1);const unsigned char*p=CVPixelBufferGetBaseAddressOfPlane(b,0);size_t n=CVPixelBufferGetBytesPerRowOfPlane(b,0);int v=0,wide=CVPixelBufferGetPixelFormatType(b)>>24=='x';for(int i=0;i<16;i++)v|=(p[n*8+((i*16+8)<<wide)+wide]>128)<<i;CVPixelBufferUnlockBaseAddress(b,1);return v;}
static void key(unsigned short c){NSWindow*w=window();[w.contentView keyDown:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:w.windowNumber context:nil characters:@"" charactersIgnoringModifiers:@"" isARepeat:NO keyCode:c]];}
static void tick(void){[(id)NSApp.delegate performSelector:NSSelectorFromString(@"tick:") withObject:nil];}
static void layer_matches(void){if(!(window().occlusionState&NSWindowOcclusionStateVisible))return;/* covered windows are not refreshed */if(@available(macOS 14.4,*)){CVPixelBufferRef b=[((AVSampleBufferDisplayLayer*)video().layer.sublayers.firstObject).sampleBufferRenderer copyDisplayedPixelBuffer];if(b){compared++;CHECK(lamp_movie_picture&&index_of(b)==index_of(lamp_movie_picture));CVPixelBufferRelease(b);}}}
static void open_file(const char*p){CHECK([(id)NSApp.delegate application:NSApp openFile:@(p)]||1);}
static void nothing(id s,SEL c,BOOL f){(void)s;(void)c;(void)f;}
static BOOL refuse(id s,SEL c,long p){(void)s;(void)c;(void)p;return NO;}
static BOOL never(id s,SEL c){(void)s;(void)c;return NO;}
static void show_only(id s,SEL c,id x){(void)c;(void)x;NSRect r=NSScreen.mainScreen.visibleFrame;[s setFrameOrigin:NSMakePoint(r.origin.x+300+(getpid()%4)*60,r.origin.y+10+(getpid()%4)*40)];[s orderFrontRegardless];}
static NSUInteger mask(id s,SEL c){NSUInteger m=((NSUInteger(*)(id,SEL))real_mask)(s,c);return fake_fullscreen?m|NSWindowStyleMaskFullScreen:m;}
static void replace(Class k,SEL s,IMP f){method_setImplementation(class_getInstanceMethod(k,s),f);}
static void finished(id s,SEL c,id x){(void)s;(void)c;(void)x;CHECK(stage==14&&!lamp_allocated_bytes&&!lamp_movie_picture&&lamp_movie_state==0&&lamp_state==0);
    printf("{\"stages\":%d,\"layer_pictures_compared\":%d,\"movie_window\":[%.0f,%.0f]}\n",stage,compared,movie_size.width,movie_size.height);fflush(stdout);_exit(0);}
int main(int argc,char**argv){@autoreleasepool{
    (void)argc;[NSApplication.sharedApplication setActivationPolicy:NSApplicationActivationPolicyAccessory];
    replace(NSApplication.class,@selector(setActivationPolicy:),(IMP)refuse);replace(NSApplication.class,@selector(activateIgnoringOtherApps:),(IMP)nothing);
    replace(NSWindow.class,@selector(makeKeyAndOrderFront:),(IMP)show_only);replace(NSWindow.class,@selector(canBecomeKeyWindow),(IMP)never);replace(NSWindow.class,@selector(canBecomeMainWindow),(IMP)never);
    real_mask=method_getImplementation(class_getInstanceMethod(NSWindow.class,@selector(styleMask)));replace(NSWindow.class,@selector(styleMask),(IMP)mask);
    replace(NSApplication.class,@selector(terminate:),(IMP)finished);
    [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent*(NSEvent*e){(void)e;return nil;}];
    lamp_set_volume(0);const char*movie=getenv("LAMP_TEST_MOVIE"),*audio=getenv("LAMP_TEST_AUDIO"),*m4a=getenv("LAMP_TEST_M4A");CHECK(movie&&audio&&m4a);
    dispatch_source_t t=dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER,0,0,dispatch_get_main_queue());dispatch_source_set_timer(t,DISPATCH_TIME_NOW,250*NSEC_PER_MSEC,0);
    const char*second=getenv("LAMP_TEST_LIST");
    if(second)dispatch_source_set_event_handler(t,^{switch(stage++){
        case 0:break;
        case 1:{CHECK(window()&&button(@"◀◀")&&button(@"▶▶"));[(id)NSApp.delegate application:NSApp openFiles:@[@(movie),@(audio),@(second)]];CHECK(lamp_movie_state==1&&video()&&!video().hidden&&[window().title hasSuffix:@"(1 of 3)"]);break;}
        case 2:key(45);CHECK(lamp_movie_state==0&&lamp_state==1&&video().hidden&&[window().title hasSuffix:@"(2 of 3)"]&&text(@"(2 of 3)"));break;
        case 3:[button(@"▶▶") performClick:nil];CHECK(lamp_movie_state==1&&!video().hidden&&[window().title hasPrefix:@(second).lastPathComponent]&&[window().title hasSuffix:@"(3 of 3)"]);break;
        case 4:layer_matches();[button(@"◀◀") performClick:nil];CHECK(lamp_movie_state==0&&lamp_state==1&&[window().title hasSuffix:@"(2 of 3)"]);break;
        case 5:key(35);CHECK(lamp_movie_state==1&&[window().title hasSuffix:@"(1 of 3)"]);key(124);CHECK(lamp_movie_time==lamp_movie_end);break;
        case 6:case 7:case 8:case 9:case 10:case 11:if([window().title hasSuffix:@"(2 of 3)"]){CHECK(lamp_state==1&&!lamp_movie_state&&video().hidden);stage=12;}break; /* it goes on by itself */
        case 12:CHECK([window().title hasSuffix:@"(2 of 3)"]);[button(@"Stop") performClick:nil];CHECK(!lamp_state&&button(@"Play"));[button(@"Play") performClick:nil];CHECK(lamp_state==1&&[window().title hasSuffix:@"(2 of 3)"]);
            open_file(movie);CHECK(lamp_movie_state==1&&[window().title isEqual:@(movie).lastPathComponent]);break;
        case 13:if(lamp_movie_presented<2){static int waits;CHECK(waits++<8);stage=13;break;}key(12);break; /* the audio device has just restarted */
        default:CHECK(!"the list did not finish");}});
    else dispatch_source_set_event_handler(t,^{switch(stage++){
        case 0:break;
        case 1:CHECK(window()&&!video());small=window().contentView.bounds.size;open_file(movie);CHECK(lamp_movie_state==1&&lamp_state==1);CHECK(video()&&!video().hidden);break;
        case 2:{movie_size=window().contentView.bounds.size;NSRect f=video().frame;CHECK(f.origin.y==152&&f.size.width==movie_size.width&&f.size.height==movie_size.height-152);CHECK(movie_size.width>=620&&!text(@"LAMP")&&!text(@"Drop"));
            CHECK(lamp_movie_presented>=1);CHECK(button(@"Pause"));[button(@"Pause") performClick:nil];CHECK(lamp_movie_state==2&&lamp_state==2);mark=lamp_movie_time;shown=lamp_movie_presented;break;}
        case 3:layer_matches();CHECK(lamp_movie_time==mark&&lamp_movie_presented==shown&&button(@"Play")&&!button(@"Pause"));key(47);CHECK(lamp_movie_presented==shown+1);break;
        case 4:{layer_matches();NSSlider*s=timeline();CHECK(s);s.doubleValue=.5;[s sendAction:s.action to:s.target];CHECK(lamp_movie_time>lamp_movie_end/2-1000&&lamp_movie_time<=lamp_movie_end/2+1000);tick();CHECK(text(@"0:02"));break;}
        case 5:layer_matches();key(123);CHECK(lamp_movie_time==0);tick();CHECK(timeline().doubleValue==0);key(124);CHECK(lamp_movie_time==lamp_movie_end);key(115);CHECK(lamp_movie_time==0);break;
        case 6:layer_matches();fake_fullscreen=1;[(id)NSApp.delegate performSelector:NSSelectorFromString(@"windowDidEnterFullScreen:") withObject:nil];CHECK(NSEqualRects(video().frame,window().contentView.bounds));
            fake_fullscreen=0;[(id)NSApp.delegate performSelector:NSSelectorFromString(@"windowDidExitFullScreen:") withObject:nil];CHECK(video().frame.origin.y==152);key(49);CHECK(lamp_movie_state==1);break;
        case 7:CHECK(lamp_movie_time>50000000);open_file(audio);CHECK(lamp_movie_state==0&&lamp_state==1&&!lamp_movie_picture&&video().hidden);break;
        case 8:CHECK(text(@"LAMP")&&NSEqualSizes(window().contentView.bounds.size,small));open_file(movie);CHECK(lamp_movie_state==1&&!video().hidden);break;
        case 9:[button(@"Stop") performClick:nil];CHECK(lamp_movie_state==0&&lamp_state==0&&video().hidden);break;
        case 10:tick();CHECK(button(@"Play"));[button(@"Play") performClick:nil];CHECK(lamp_movie_state==1&&!video().hidden);break;
        case 11:open_file(m4a);CHECK(lamp_movie_state==0&&lamp_state==1&&video().hidden);break;
        case 12:open_file("/nonexistent.mp4");CHECK(lamp_movie_state==0&&lamp_state==4&&text(@"Unable to play"));open_file(movie);CHECK(lamp_movie_state==1);break;
        case 13:CHECK(lamp_movie_presented>1&&!lamp_movie_dropped);key(12);break;
        default:CHECK(!"the app did not quit");}});
    dispatch_resume(t);char*args[]={argv[0],0};return lamp_ui_main(1,args);}}
