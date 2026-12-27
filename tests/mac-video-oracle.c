/* Test-only driver for the native video session: replay, partial rewind,
   timestamps, repeated open/close and released memory. Never shipped. */
#include <CoreVideo/CoreVideo.h>
#include <malloc/malloc.h>
#include <mach/mach.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
extern int lamp_init(void),lamp_video_open(const char*,int),lamp_video_next(void),lamp_video_rewind(void),lamp_video_seek(int64_t);
extern void lamp_video_close(void);
extern uint64_t lamp_video_copy(void*),lamp_video_picture_bytes(void),lamp_video_inputs,lamp_video_outputs,lamp_allocated_bytes;
extern int64_t lamp_video_show,lamp_video_show_duration,lamp_video_end;
extern CVPixelBufferRef lamp_video_picture;
extern unsigned lamp_video_cancel;
static uint64_t checks;
#define CHECK(x) do{checks++;if(!(x)){fprintf(stderr,"mac-video line %d: %s\n",__LINE__,#x);exit(1);}}while(0)
static uint64_t hash(const unsigned char*p,uint64_t n,uint64_t h){for(uint64_t i=0;i<n;i++)h=(h^p[i])*1099511628211ull;return h;}
static uint64_t footprint(void){task_vm_info_data_t v;mach_msg_type_number_t n=TASK_VM_INFO_COUNT;return task_info(mach_task_self(),TASK_VM_INFO,(task_info_t)&v,&n)?0:v.phys_footprint;}
int main(int argc,char**argv){
    CHECK(argc==3&&lamp_init());int loops=atoi(argv[2]);
    CHECK(lamp_video_open(argv[1],1)==0);
    uint64_t bytes=lamp_video_picture_bytes(),frames=0,total=0,seeks=0,first[4096],capacity=4096;static int64_t shown[4096],ends[4096];unsigned char*pixels=malloc(bytes+64);
    memset(pixels+bytes,0xa5,64);
    printf("{\"end\":%lld,\"inputs\":%llu,\"pictures\":[",(long long)lamp_video_end,(unsigned long long)lamp_video_inputs);
    int result;char colors[3][64]={"","",""};
    while((result=lamp_video_next())==1){
        CHECK(lamp_video_picture&&frames<capacity&&lamp_video_copy(pixels)==bytes);
        for(int i=0;i<64;i++)CHECK(pixels[bytes+i]==0xa5);
        if(!frames){CFStringRef keys[3]={kCVImageBufferColorPrimariesKey,kCVImageBufferTransferFunctionKey,kCVImageBufferYCbCrMatrixKey};
            for(int i=0;i<3;i++){CFTypeRef v=CVBufferCopyAttachment(lamp_video_picture,keys[i],0);if(v){CFStringGetCString(v,colors[i],64,kCFStringEncodingUTF8);CFRelease(v);}}}
        first[frames]=hash(pixels,bytes,1469598103934665603ull);
        shown[frames]=lamp_video_show;ends[frames]=lamp_video_show+lamp_video_show_duration;
        printf("%s[%lld,%lld]",frames?",":"",(long long)lamp_video_show,(long long)lamp_video_show_duration);frames++;
    }
    CHECK(result==0&&frames&&frames==lamp_video_outputs&&!lamp_video_picture);
    CHECK(lamp_video_next()==0); // the end is stable
    // Rewind from every kind of position; output restarts exactly.
    for(int pass=0;pass<4;pass++){
        CHECK(lamp_video_rewind());uint64_t stop=pass==3?frames:(frames*(pass+1))/5;
        for(uint64_t i=0;i<stop;i++){CHECK(lamp_video_next()==1&&lamp_video_copy(pixels)==bytes);CHECK(hash(pixels,bytes,1469598103934665603ull)==first[i]);total++;}
    }
    // After a seek, skipped and streamed references must give identical pictures.
    if(lamp_video_end)for(uint64_t k=0;k<16;k++){
        uint64_t i=k==0?0:k==1?frames-1:(k*7919)%frames;int64_t target=k&1?shown[i]:shown[i]+(ends[i]-shown[i])/2;
        CHECK(lamp_video_seek(target));do CHECK(lamp_video_next()==1);while(lamp_video_show+lamp_video_show_duration<=target);
        for(uint64_t j=i;j<frames&&j<i+5;j++){CHECK(lamp_video_show==shown[j]&&lamp_video_copy(pixels)==bytes&&hash(pixels,bytes,1469598103934665603ull)==first[j]);total++;if(j+1<frames)CHECK(lamp_video_next()==1);}
        seeks++;
        if(k%5==4){CHECK(lamp_video_seek(shown[frames-1]));CHECK(lamp_video_rewind());} // abandon streamed work
    }
    // Beyond the end the last picture still comes out.
    if(lamp_video_end){CHECK(lamp_video_seek(lamp_video_end+1000000000)&&lamp_video_next()==1&&lamp_video_copy(pixels)==bytes&&hash(pixels,bytes,1469598103934665603ull)==first[frames-1]&&!lamp_video_next());}
    // Cancellation sticks until the next rewind.
    CHECK(lamp_video_rewind()&&lamp_video_next()==1);lamp_video_cancel=1;CHECK(lamp_video_next()==-1);lamp_video_cancel=0;CHECK(lamp_video_next()==-1);
    CHECK(lamp_video_rewind()&&lamp_video_next()==1&&lamp_video_copy(pixels)==bytes&&hash(pixels,bytes,1469598103934665603ull)==first[0]);
    lamp_video_close();lamp_video_close();CHECK(!lamp_video_picture&&!lamp_allocated_bytes);
    CHECK(lamp_video_open("/nonexistent/video.mp4",1)==1&&!lamp_allocated_bytes);
    uint64_t settled=0,last=0;
    for(int i=0;i<loops;i++){
        CHECK(lamp_video_open(argv[1],i&1)==0);for(int j=0;j<=i%7;j++)CHECK(lamp_video_next()>=0);
        lamp_video_close();CHECK(!lamp_allocated_bytes);last=footprint();if(i==loops/2)settled=last;
    }
    // Sessions and surfaces must not accumulate across the second half.
    CHECK(loops<4||last<settled+8*1024*1024);
    printf("],\"colors\":[\"%s\",\"%s\",\"%s\"],\"frames\":%llu,\"replayed\":%llu,\"seeks\":%llu,\"reopens\":%d,\"footprint_growth\":%lld,\"checks\":%llu}\n",colors[0],colors[1],colors[2],(unsigned long long)frames,(unsigned long long)total,(unsigned long long)seeks,loops,(long long)(last-settled),(unsigned long long)checks);
    free(pixels);return 0;
}
