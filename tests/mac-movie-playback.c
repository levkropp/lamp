/* Test-only: real synchronized playback through Core Audio at volume zero.
   Reads the engine's audio position beside every presented picture. */
#include <CoreVideo/CoreVideo.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
extern int lamp_init(void),lamp_audio_init(void),lamp_movie_open(const char*),lamp_movie_tick(void),lamp_movie_step(void),lamp_clock(void*);
extern void lamp_movie_close(void),lamp_movie_toggle(void),lamp_movie_seek(int64_t),lamp_movie_seek_soon(int64_t),lamp_set_volume(float);
extern CVPixelBufferRef lamp_movie_picture;extern int64_t lamp_movie_time,lamp_movie_end;
extern unsigned lamp_movie_seeking,lamp_movie_state,lamp_state,lamp_error;extern int lamp_movie_error;
extern uint64_t lamp_movie_presented,lamp_movie_dropped,lamp_allocated_bytes;
typedef struct{uint64_t epoch;int64_t ns;uint32_t state,r0;uint64_t frames;uint32_t rate,r1;}Snap;
static uint64_t now(void){return clock_gettime_nsec_np(CLOCK_UPTIME_RAW);}
#define CHECK(x) do{if(!(x)){fprintf(stderr,"movie line %d: %s (state %u audio %u time %lld end %lld shown %llu dropped %llu)\n",__LINE__,#x,lamp_movie_state,lamp_state,(long long)lamp_movie_time,(long long)lamp_movie_end,(unsigned long long)lamp_movie_presented,(unsigned long long)lamp_movie_dropped);exit(1);}}while(0)
/* Pictures carry their index as a 16-bit binary pattern of 16 px blocks. */
static int index_of(void){CVPixelBufferRef b=lamp_movie_picture;if(!b)return -1;CVPixelBufferLockBaseAddress(b,1);const unsigned char*p=CVPixelBufferGetBaseAddressOfPlane(b,0);size_t n=CVPixelBufferGetBytesPerRowOfPlane(b,0);int v=0,wide=CVPixelBufferGetPixelFormatType(b)>>24=='x';for(int i=0;i<16;i++)v|=(p[n*8+((i*16+8)<<wide)+wide]>128)<<i;CVPixelBufferUnlockBaseAddress(b,1);return v;}
static int64_t pts[100000];static int count;
int64_t lamp_movie_wait(void);
/* As a window would: tick, then sleep as long as it asks. */
static void settle(void){uint64_t begin=now();while(lamp_movie_seeking){CHECK(now()-begin<5000000000ull&&lamp_movie_wait()==1000000);uint64_t n=lamp_movie_presented;int changed=lamp_movie_tick();CHECK(changed==(lamp_movie_presented!=n));usleep(200);}}
int main(int argc,char**argv){
    CHECK(argc>=5&&lamp_init()&&!lamp_audio_init());int audio=atoi(argv[3]);double play=atof(argv[4]);
    FILE*f=fopen(argv[2],"r");CHECK(f);long long t;while(fscanf(f,"%lld",&t)==1)pts[count++]=t;fclose(f);
    lamp_set_volume(0);
    CHECK(lamp_movie_open(argv[1])==0);CHECK(lamp_movie_state==2&&index_of()==0&&lamp_movie_time==0&&lamp_movie_presented==1);
    CHECK(audio==(lamp_state==2));
    usleep(60000);CHECK(!lamp_movie_tick()&&lamp_movie_time==0); // paused holds
    lamp_movie_toggle();CHECK(lamp_movie_state==1);
    int last=0,late=0,shown=0,early=0;int64_t worst=0,sum=0;uint64_t begin=now(),tickmax=0;int64_t wallbase=-1,drift=0;
    while(lamp_movie_state==1&&(now()-begin)/1e9<play){
        uint64_t a=now();int changed=lamp_movie_tick();uint64_t b=now();if(b-a>tickmax)tickmax=b-a;
        if(changed){int i=index_of();CHECK(i>last&&i<count&&lamp_movie_wait()<=100000000);Snap s;int64_t clock=lamp_movie_time;
            if(audio&&lamp_state==1){CHECK(lamp_clock(&s));CHECK(s.ns+100000000>=clock&&s.ns<=clock+100000000);}
            int64_t error=clock-pts[i];if(error<0)early++;if(error>worst)worst=error;sum+=error;shown++;last=i;}
        if(lamp_movie_time>500000000){int64_t w=(int64_t)(now()-begin)-lamp_movie_time;if(wallbase<0)wallbase=w;int64_t d=w-wallbase;if(d<0)d=-d;if(d>drift)drift=d;}
        usleep(2000);}
    CHECK(!early&&shown);uint64_t played_dropped=lamp_movie_dropped;
    printf("{\"presented\":%d,\"dropped\":%llu,\"worst_late_ms\":%.2f,\"mean_late_ms\":%.2f,\"audio_vs_host_drift_ms\":%.2f,\"longest_tick_ms\":%.2f",shown,(unsigned long long)played_dropped,worst/1e6,sum/1e6/shown,drift/1e6,tickmax/1e6);
    /* Pause freezes both streams. */
    if(lamp_movie_state==3){lamp_movie_seek(0);lamp_movie_toggle();for(int i=0;i<150;i++){lamp_movie_tick();usleep(2000);}}
    CHECK(lamp_movie_state==1);lamp_movie_toggle();CHECK(lamp_movie_state==2);int64_t frozen=lamp_movie_time;int at=index_of();
    usleep(150000);CHECK(!lamp_movie_tick()&&lamp_movie_time==frozen&&index_of()==at);
    /* Steps advance exactly one picture and set its time. */
    for(int i=1;i<=3&&at+i<count;i++){CHECK(lamp_movie_step()==1);CHECK(index_of()==at+i);CHECK(lamp_movie_time==pts[at+i]);}
    /* Accurate paused seeks: the picture whose interval contains the time. */
    int seeks=0;uint64_t slowest=0;unsigned r=12345;
    for(int k=0;k<24;k++){r=r*1103515245u+12345u;int i=k==0?0:k==1?count-1:(int)((r>>8)%count);int64_t end=i+1<count?pts[i+1]:pts[i]+20000000;int64_t target=k&1?pts[i]:pts[i]+(end-pts[i])/2;
        uint64_t a=now();lamp_movie_seek(target);a=now()-a;if(a>slowest)slowest=a;
        if(index_of()!=i){fprintf(stderr,"seek %lld picture %d expected %d\n",(long long)target,index_of(),i);return 1;}
        CHECK(lamp_movie_state==2&&lamp_movie_time==target);Snap s;if(audio&&lamp_state==2&&lamp_clock(&s))CHECK(s.ns<=target&&target-s.ns<200000);seeks++;}
    CHECK(lamp_movie_wait()>=1000000&&lamp_movie_wait()<=100000000);
    /* The same in slices: time moves at once, the picture when it is ready. */
    int sliced=0;for(int k=0;k<24;k++){r=r*1103515245u+12345u;int i=(int)((r>>8)%count);int64_t end=i+1<count?pts[i+1]:pts[i]+20000000,target=k&1?pts[i]:pts[i]+(end-pts[i])/2;int old=index_of();
        lamp_movie_seek_soon(target);CHECK(lamp_movie_seeking&&lamp_movie_time==target&&lamp_movie_state==2&&index_of()==old);settle();
        CHECK(index_of()==i&&lamp_movie_time==target&&lamp_movie_state==2);Snap s;if(audio&&lamp_state==2&&lamp_clock(&s))CHECK(s.ns<=target&&target-s.ns<200000);sliced++;}
    /* A dragged timeline: requests outrun the seeks, the last one counts. */
    for(int k=0;k<4;k++){int i=0;for(int j=0;j<30;j++){r=r*1103515245u+12345u;i=(int)((r>>8)%count);lamp_movie_seek_soon(pts[i]);CHECK(lamp_movie_time==pts[i]);for(unsigned n=(r>>4)%3;n;n--)lamp_movie_tick();}
        settle();CHECK(index_of()==i&&lamp_movie_time==pts[i]&&lamp_movie_state==2);}
    /* Commands during a seek. */
    {int i=count/3,j=count-4;lamp_movie_seek_soon(pts[j]);CHECK(lamp_movie_step()==1&&!lamp_movie_seeking&&index_of()==j+1&&lamp_movie_time==pts[j+1]&&lamp_movie_state==2);
        lamp_movie_seek_soon(pts[i]);lamp_movie_seek_soon(pts[j]);lamp_movie_seek(pts[i]);CHECK(!lamp_movie_seeking&&index_of()==i&&lamp_movie_time==pts[i]);
        lamp_movie_seek_soon(pts[j]);lamp_movie_toggle();lamp_movie_toggle();CHECK(lamp_movie_state==2);settle();CHECK(index_of()==j&&lamp_movie_state==2);
        lamp_movie_seek_soon(pts[i]);lamp_movie_toggle();CHECK(lamp_movie_state==1&&lamp_movie_seeking);settle();CHECK(lamp_movie_state==1&&index_of()>=i&&lamp_state!=2);
        begin=now();while(lamp_movie_time<pts[i]+200000000&&now()-begin<2000000000ull){lamp_movie_tick();usleep(1000);}CHECK(lamp_movie_time>=pts[i]+200000000&&index_of()>i);
        lamp_movie_seek_soon(pts[i]);CHECK(lamp_movie_state==1);settle();CHECK(lamp_movie_state==1);lamp_movie_toggle();CHECK(lamp_movie_state==2);
        lamp_movie_seek_soon(lamp_movie_end+1000000000);settle();CHECK(index_of()==count-1&&lamp_movie_time==lamp_movie_end);}
    /* A longer audio track keeps the last picture. */
    lamp_movie_seek(0);lamp_movie_seek(lamp_movie_end-1000000);CHECK(index_of()==count-1&&lamp_movie_state==2);
    /* Seek while playing continues; then play through the end and replay. */
    lamp_movie_toggle();lamp_movie_seek(lamp_movie_end-600000000);CHECK(lamp_movie_state==1);begin=now();
    while(lamp_movie_state==1&&now()-begin<4000000000ull){lamp_movie_tick();usleep(2000);}
    CHECK(lamp_movie_state==3&&lamp_movie_time==lamp_movie_end&&index_of()==count-1&&!lamp_movie_error);
    lamp_movie_toggle();CHECK(lamp_movie_state==1&&index_of()==0);begin=now();while(lamp_movie_time<150000000&&now()-begin<2000000000ull){lamp_movie_tick();usleep(2000);}CHECK(lamp_movie_time>=150000000);
    printf(",\"sliced_seeks\":%d,\"exact_seeks\":%d,\"slowest_seek_ms\":%.1f,\"end_ns\":%lld}\n",sliced,seeks,slowest/1e6,(long long)lamp_movie_end);
    lamp_movie_seek_soon(pts[count-1]);lamp_movie_tick();lamp_movie_close();lamp_movie_close();CHECK(!lamp_movie_seeking);CHECK(!lamp_allocated_bytes&&!lamp_movie_picture&&lamp_movie_state==0);
    /* The decoder thread must stop cleanly whatever it is doing. */
    for(int k=0;k<15;k++){CHECK(lamp_movie_open(argv[1])==0);r=r*1103515245u+12345u;int n=(r>>16)%4;if(n)lamp_movie_toggle();
        for(int j=0;j<(int)((r>>20)%5);j++){r=r*1103515245u+12345u;lamp_movie_seek_soon(pts[(r>>8)%count]);if(r&64)lamp_movie_tick();if(r&128)usleep((r>>9)%3000);if((r&0x300)==0x300)lamp_movie_step();}
        lamp_movie_close();CHECK(!lamp_allocated_bytes&&!lamp_movie_picture&&!lamp_movie_seeking&&lamp_movie_state==0);}
    CHECK(lamp_movie_open("/nonexistent.mp4")==1&&!lamp_allocated_bytes);return 0;}
