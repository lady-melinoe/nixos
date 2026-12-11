#ifndef config_h_INCLUDED
#define config_h_INCLUDED

#define DEFAULT_FONT "Sans 16"
#define DEFAULT_ROUNDING 8
static const int transparency = 255;

struct clr_scheme schemes[] = {
{
  .bg = {.bgra = {44, 34, 33, transparency}},          /* #21222c */
  .fg = {.bgra = {90, 71, 68, transparency}},          /* #44475a */
  .high = {.bgra = {249, 147, 189, transparency}},     /* #bd93f9 purple */
  .swipe = {.bgra = {198, 121, 255, 64}},              /* #ff79c6 pink */
  .text = {.bgra = {242, 248, 248, transparency}},     /* #f8f8f2 */
  .text_press = {.bgra = {54, 42, 40, transparency}},  /* #282a36 */
  .text_swipe = {.bgra = {242, 248, 248, transparency}},
  .font = DEFAULT_FONT,
  .rounding = DEFAULT_ROUNDING,
},
{
  .bg = {.bgra = {44, 34, 33, transparency}},
  .fg = {.bgra = {54, 42, 40, transparency}},          /* #282a36 */
  .high = {.bgra = {198, 121, 255, transparency}},     /* #ff79c6 pink */
  .swipe = {.bgra = {198, 121, 255, 64}},
  .text = {.bgra = {249, 147, 189, transparency}},     /* #bd93f9 purple */
  .text_press = {.bgra = {54, 42, 40, transparency}},
  .text_swipe = {.bgra = {249, 147, 189, transparency}},
  .font = DEFAULT_FONT,
  .rounding = DEFAULT_ROUNDING,
},
{
  .bg = {.bgra = {44, 34, 33, transparency}},
  .fg = {.bgra = {54, 42, 40, transparency}},
  .high = {.bgra = {123, 250, 80, transparency}},      /* #50fa7b green */
  .swipe = {.bgra = {198, 121, 255, 64}},
  .text = {.bgra = {198, 121, 255, transparency}},     /* #ff79c6 pink */
  .text_press = {.bgra = {54, 42, 40, transparency}},
  .text_swipe = {.bgra = {198, 121, 255, transparency}},
  .font = DEFAULT_FONT,
  .rounding = DEFAULT_ROUNDING,
}
};

static enum layout_id layers[] = {
  Full,
  Sym,
  Emoji,
  NumLayouts
};

static enum layout_id landscape_layers[] = {
  Full,
  Sym,
  Emoji,
  NumLayouts
};

#endif
