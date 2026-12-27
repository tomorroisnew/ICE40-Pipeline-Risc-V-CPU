// A quiet sunset over the sea, on the VGA: slow waves, and a small boat that sails by.
// Nothing flashes, and nothing moves fast.
//
// Only the sea and the boat change, 7 times per second.
#include <string.h>

#define SCREEN   ((unsigned char *)0x04800000)                  // 320 x 200 pixels, RRRGGGBB
#define PICTURES (*(volatile unsigned *)0x04810000 & 0xFFFF)    // Counts the pictures on the monitor

#define WIDTH   320
#define HORIZON 120                 // The sky is above this row, the sea below
#define SEA     80                  // Rows of sea
#define MARGIN  8                   // More sea on both sides, because the waves move it sideways
#define ROW     (WIDTH + 2 * MARGIN)

// The still sea. The screen shows it with every row shifted a little
static unsigned char sea[SEA * ROW];

// From the top of the sky to the horizon
static const unsigned char sky[] = {
    0x01, 0x21, 0x22, 0x42, 0x46, 0x66, 0x86, 0x8A, 0xAA, 0xA9, 0xCD, 0xD1, 0xF1, 0xF5
};
// From the horizon to the front: the same colours, but darker
static const unsigned char water[] = { 0xAD, 0x89, 0x85, 0x65, 0x46, 0x42, 0x22, 0x21, 0x01, 0x01 };

// Mixes two colours, so that the sky has no hard edges
static const unsigned char dither[4][4] = { {0, 8, 2, 10}, {12, 4, 14, 6}, {3, 11, 1, 9}, {15, 7, 13, 5} };

// One wave, 64 steps, from -16 to 16
static const signed char wave[64] = {
      0,   2,   3,   5,   6,   8,   9,  10,  11,  12,  13,  14,  15,  15,  16,  16,
     16,  16,  16,  15,  15,  14,  13,  12,  11,  10,   9,   8,   6,   5,   3,   2,
      0,  -2,  -3,  -5,  -6,  -8,  -9, -10, -11, -12, -13, -14, -15, -15, -16, -16,
    -16, -16, -16, -15, -15, -14, -13, -12, -11, -10,  -9,  -8,  -6,  -5,  -3,  -2
};

// The boat, 16 x 18. '#' is the hull, 'o' the sails
#define BOAT_W 16
#define BOAT_H 18
static const char boat[BOAT_H][BOAT_W + 1] = {
    "       #        ",
    "       #o       ",
    "      o#o       ",
    "      o#oo      ",
    "     oo#oo      ",
    "     oo#ooo     ",
    "    ooo#ooo     ",
    "    ooo#oooo    ",
    "   oooo#oooo    ",
    "   oooo#ooooo   ",
    "  ooooo#ooooo   ",
    "  ooooo#oooooo  ",
    " oooooo#oooooo  ",
    "       #        ",
    "################",
    " ############## ",
    "  ############  ",
    "   ##########   "
};
static unsigned char behind[BOAT_H][BOAT_W];            // What the boat covers in the sky
static unsigned char behind_sea[BOAT_H][BOAT_W];        // and its reflection in the sea

// How high the hills are at x
static int hills(int x) {
    int left = 34 - (x >> 2), right = (x >> 2) - 52;    // Two slopes, down to the middle
    int height = left > right ? left : right;
    if (height <= 0) return 0;
    return height + (wave[(x + (x >> 2)) & 63] >> 2) + (wave[(3 * x) & 63] >> 3);
}

static void draw_sky(void) {
    for (int y = 0; y < HORIZON; y++) {
        int place = y * (sizeof sky - 1) * 16 / (HORIZON - 1);  // In sixteenths of a colour
        const unsigned char *colour = sky + (place >> 4);
        int part = place & 15;
        unsigned char *line = SCREEN + y * WIDTH;
        for (int x = 0; x < WIDTH; x++) line[x] = colour[part > dither[y & 3][x & 3]];
    }

    // The sun: a circle, half of it below the horizon
    for (int y = -30; y < 0; y++) {
        int half = 0;
        while (half * half + y * y < 30 * 30) half++;
        for (int x = -half; x < half; x++) SCREEN[(HORIZON + y) * WIDTH + 160 + x] = 0xFE;
    }

    for (int x = 0; x < WIDTH; x++)
        for (int h = hills(x); h > 0; h--) SCREEN[(HORIZON - h) * WIDTH + x] = 0x21;

    // Some stars in the dark part
    unsigned random = 7;
    for (int i = 0; i < 24; i++) {
        random = (random << 5) - random + 12345;
        int x = (random >> 8) & 511, y = (random >> 18) & 31;
        if (x < WIDTH) SCREEN[y * WIDTH + x] = 0x6E;
    }
}

static void make_sea(void) {
    for (int y = 0; y < SEA; y++) {
        unsigned char *line = sea + y * ROW;
        for (int x = 0; x < ROW; x++) {
            line[x] = water[y >> 3];
            if (hills(x - MARGIN) > y + (y >> 1)) line[x] = 0x21;       // The hills, upside down
        }

        // The sun on the water: short stripes, wider and darker towards the front
        if ((y & 3) != 3) {
            int half = 27 - (y >> 2) + (wave[(y * 11) & 63] >> 1);
            unsigned char colour = y < 16 ? 0xF9 : y < 36 ? 0xF1 : y < 56 ? 0xCD : 0xA9;
            for (int x = -half; x < half; x++) line[MARGIN + 160 + x] = colour;
        }
    }
}

// Puts back what was behind the boat, or draws the boat at x
static void move_boat(int old_x, int x) {
    for (int y = 0; y < BOAT_H; y++) {
        unsigned char *up = SCREEN + (HORIZON - BOAT_H + y) * WIDTH;
        unsigned char *down = sea + (BOAT_H - 1 - y) * ROW + MARGIN;
        if (old_x >= 0)
            for (int i = 0; i < BOAT_W; i++) { up[old_x + i] = behind[y][i]; down[old_x + i] = behind_sea[y][i]; }
        for (int i = 0; i < BOAT_W; i++) {
            behind[y][i] = up[x + i];
            behind_sea[y][i] = down[x + i];
            char c = boat[y][i];
            if (c == '#') { up[x + i] = 0x20; down[x + i] = 0x20; }
            if (c == 'o') { up[x + i] = 0xFA; down[x + i] = 0xAD; }
        }
    }
}

// Shows the sea. Every row moves sideways like a wave, the ones in front further
static void show_sea(int time) {
    int far = 0;                                        // How far this row is along the wave
    for (int y = 0; y < SEA; y++) {
        int shift = wave[(far + time) & 63];
        shift = y < 12 ? shift >> 4 : y < 32 ? shift >> 3 : shift >> 2;
        far += 13 - (y >> 3);                           // Waves look longer in front

        memcpy(SCREEN + (HORIZON + y) * WIDTH, sea + y * ROW + MARGIN + shift, WIDTH);
    }
}

int main(void) {
    memset(SCREEN, 0, WIDTH * 200);
    draw_sky();
    make_sea();

    int time = 0, boat_x = 40, direction = 1;
    move_boat(-1, boat_x);
    show_sea(time);
    while (1) {
        unsigned now = PICTURES;
        while (PICTURES == now) {}                      // The screen has just finished a picture
        now = PICTURES;
        if (now % 8 != 0) continue;                     // Nothing moves in the others

        if (now % 16 == 0) {                            // The boat: three or four pixels per second
            if (boat_x == 0) direction = 1;
            if (boat_x == WIDTH - BOAT_W) direction = -1;
            move_boat(boat_x, boat_x + direction);
            boat_x += direction;
        }
        show_sea(time++);                               // One wave takes 9 seconds
    }
}
