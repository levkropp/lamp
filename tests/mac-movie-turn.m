/* Test-only: capture this process's own movie window and check that the four
   colored corners of a rotated file appear where its rotation puts them. */
#import <AVFoundation/AVFoundation.h>
#import <AppKit/AppKit.h>
#import <dlfcn.h>
#import <objc/runtime.h>
extern int lamp_init(void),lamp_audio_init(void),lamp_movie_window(const char*,double);
extern void lamp_set_volume(float);extern unsigned lamp_movie_state,lamp_video_rotation;extern uint64_t lamp_allocated_bytes;
#define CHECK(x) do{if(!(x)){fprintf(stderr,"turn line %d stage %d: %s\n",__LINE__,stage,#x);exit(1);}}while(0)
static int stage,captured,turns;static double source_w,source_h;
static NSWindow*window(void){for(NSWindow*w in NSApp.windows)if([w.contentView isKindOfClass:NSClassFromString(@"LAMPMovieView")])return w;return nil;}
static void key(unsigned short code){NSWindow*w=window();[w.contentView keyDown:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:w.windowNumber context:nil characters:@"" charactersIgnoringModifiers:@"" isARepeat:NO keyCode:code]];}
/* 0 red, 1 green, 2 blue, 3 white, 4 black, -1 anything else */
static int color(NSBitmapImageRep*b,double x,double y){NSColor*c=[[b colorAtX:x y:y] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];double r=c.redComponent,g=c.greenComponent,u=c.blueComponent;
    if(r>.7&&g>.7&&u>.7)return 3;if(r<.15&&g<.15&&u<.15)return 4;if(r>.6&&g<.4&&u<.4)return 0;if(g>.6&&r<.55&&u<.55)return 1;if(u>.6&&r<.4&&g<.4)return 2;return -1;}
static void check(void){
    typedef CGImageRef(*Capture)(CGRect,uint32_t,uint32_t,uint32_t);Capture capture=(Capture)dlsym(RTLD_DEFAULT,"CGWindowListCreateImage");CHECK(capture);
    NSWindow*w=window();CGImageRef i=capture(CGRectNull,1<<3,(uint32_t)w.windowNumber,1);CHECK(i);
    NSBitmapImageRep*b=[[NSBitmapImageRep alloc]initWithCGImage:i];CGImageRelease(i);
    NSSize v=w.contentView.bounds.size;double scale=b.pixelsWide/w.frame.size.width,top=b.pixelsHigh-v.height*scale;
    /* The picture keeps its shape inside the view, black around it. */
    double pw=turns&1?source_h:source_w,ph=turns&1?source_w:source_h,fit=MIN(v.width/pw,v.height/ph);pw*=fit;ph*=fit;
    double cx=v.width/2,cy=v.height/2;static const int around[4]={0,1,3,2}; /* clockwise from the top left: red green white blue */
    for(int k=0;k<4;k++){double x=cx+(k==1||k==2?1:-1)*pw*.3,y=cy+(k>=2?1:-1)*ph*.3;int seen=color(b,x*scale,top+y*scale),wanted=around[(k-turns+4)%4];
        if(seen!=wanted)fprintf(stderr,"turns %d corner %d: %d, not %d\n",turns,k,seen,wanted);CHECK(seen==wanted);}
    if(v.width-pw>20){CHECK(color(b,(v.width-pw)/4*scale,top+cy*scale)==4);}if(v.height-ph>20)CHECK(color(b,cx*scale,top+(v.height-ph)/4*scale)==4);
    captured++;}
static void no_activation(id s,SEL c,BOOL f){(void)s;(void)c;(void)f;}
static void show_only(id self,SEL sel,id sender){(void)sel;(void)sender;NSRect r=NSScreen.mainScreen.visibleFrame;int slot=atoi(getenv("LAMP_TEST_SLOT")?:"0");[self setFrameOrigin:NSMakePoint(r.origin.x+10+(slot%4)*280,r.origin.y+20+(slot/4)*300)];[self setLevel:NSFloatingWindowLevel];[self orderFrontRegardless];}
static BOOL refuse(id s,SEL c,long p){(void)s;(void)c;(void)p;return NO;}
static BOOL never(id s,SEL c){(void)s;(void)c;return NO;}
static void replace(Class k,SEL s,IMP f){method_setImplementation(class_getInstanceMethod(k,s),f);}
int main(int argc,char**argv){@autoreleasepool{
    CHECK(argc==5);turns=atoi(argv[2])/90;source_w=atof(argv[3]);source_h=atof(argv[4]);
    replace(NSApplication.class,@selector(activateIgnoringOtherApps:),(IMP)no_activation);replace(NSWindow.class,@selector(makeKeyAndOrderFront:),(IMP)show_only);
    [NSApplication.sharedApplication setActivationPolicy:NSApplicationActivationPolicyAccessory];replace(NSApplication.class,@selector(setActivationPolicy:),(IMP)refuse);
    replace(NSWindow.class,@selector(canBecomeKeyWindow),(IMP)never);replace(NSWindow.class,@selector(canBecomeMainWindow),(IMP)never);
    CHECK(lamp_init()&&!lamp_audio_init());lamp_set_volume(0);
    dispatch_source_t t=dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER,0,0,dispatch_get_main_queue());dispatch_source_set_timer(t,DISPATCH_TIME_NOW,300*NSEC_PER_MSEC,0);
    dispatch_source_set_event_handler(t,^{switch(stage++){
        case 0:case 1:break;
        case 2:{CHECK(window()&&lamp_movie_state==1&&lamp_video_rotation==(unsigned)turns*90);NSSize v=window().contentView.bounds.size;double shape=turns&1?source_h/source_w:source_w/source_h;CHECK(fabs(v.width/v.height-shape)<.02);key(49);break;}
        case 4:check();[window() setContentSize:NSMakeSize(260,180)];break;
        case 6:check();[window() setContentSize:NSMakeSize(150,230)];break;
        case 8:check();key(53);break;
        default:CHECK(stage<12);}});
    dispatch_resume(t);CHECK(lamp_movie_window(argv[1],0)==0&&!lamp_allocated_bytes);
    printf("{\"rotation\":%d,\"captures\":%d}\n",turns*90,captured);return 0;}}
