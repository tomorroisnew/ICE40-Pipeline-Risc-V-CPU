// A spinning 3D donut. The original idea: a1k0n.net/2011/07/20/donut-math.html
//
// The CPU can't multiply, so everything turns with shifts and adds:
//     a += b >> n;  b -= a >> n;
// turns the pair (a, b) by a small angle, 1 / 2^n of a radian. A whole turn takes 2 * pi * 2^n steps.
#include "uart.h"

#define WIDTH  40
#define HEIGHT 20
#define ONE    (1 << 20)                // Numbers have 20 bits behind the point: this is 1.0

typedef struct { int x, y, z; } vector; // x: right, y: up, z: away from you

static char  screen[HEIGHT][WIDTH];
static short depth[HEIGHT][WIDTH];      // How far away the letter on the screen is
static short zoom[300];                 // How big things look at each distance

static inline void turn(vector *a, vector *b, int n) {
    a->x += b->x >> n;  a->y += b->y >> n;  a->z += b->z >> n;
    b->x -= a->x >> n;  b->y -= a->y >> n;  b->z -= a->z >> n;
}

static inline int multiply(int a, unsigned b) {
    int sum = 0;
    for (; b; b >>= 1, a <<= 1)
        if (b & 1) sum += a;
    return sum;
}

// `side` and `front` lie flat in the donut, `axis` goes through its hole
static void draw(vector side, vector front, vector axis) {
    for (int i = 0; i < 201; i++) {             // Around the hole
        vector out = side, up = axis;           // `out` points out of the donut's surface

        for (int j = 0; j < 50; j++) {          // Around the tube
            turn(&out, &up, 3);
            if (out.z > ONE / 2) continue;      // The back of the donut

            // The middle of the tube is 2 away from the hole's middle, the surface 1 further.
            // You are 5 away
            int distance = (5 * ONE + 2 * side.z + out.z) >> 15;
            int size = zoom[distance];
            int column = WIDTH / 2 + (multiply((2 * side.x + out.x) >> 12, size) >> 12);
            int row = HEIGHT / 2 - (multiply((2 * side.y + out.y) >> 12, size) >> 13);

            if ((unsigned)column >= WIDTH || (unsigned)row >= HEIGHT) continue;
            if (distance >= depth[row][column]) continue;       // Something is in front of it
            depth[row][column] = distance;

            // The light comes from above and behind you
            int light = (out.y - out.z) >> 17;
            if (light < 0) light = 0;
            if (light > 11) light = 11;
            screen[row][column] = ".,-~:;=!*#$@"[light];
        }
        turn(&side, &front, 5);
    }
}

int main(void) {
    vector side = {ONE, 0, 0}, front = {0, 0, ONE}, axis = {0, ONE, 0};

    for (int i = 1; i < 300; i++) zoom[i] = 24 * 512 / i;

    print("\x1b[2J\x1b[?25l");                  // Clear the screen, hide the cursor

    while (1) {
        for (int row = 0; row < HEIGHT; row++)
            for (int column = 0; column < WIDTH; column++) {
                screen[row][column] = ' ';
                depth[row][column] = 999;
            }

        draw(side, front, axis);

        print("\x1b[H");                        // Back to the top left corner
        for (int row = 0; row < HEIGHT; row++) {
            for (int column = 0; column < WIDTH; column++) print_char(screen[row][column]);
            print("\r\n");
        }

        turn(&front, &axis, 3);                 // Tip the donut over
        vector *all[] = {&side, &front, &axis};
        for (int i = 0; i < 3; i++) {           // Turn it on the screen, like a wheel
            all[i]->x += all[i]->y >> 4;
            all[i]->y -= all[i]->x >> 4;
        }
    }
}
