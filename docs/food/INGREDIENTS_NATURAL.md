# Natural ingredients overview (phase 2: IFCT 2017 item matching)

Total: 184 ingredients. Data: `ingredients_natural.json`. Dishes: `dishes_to_define.json`. Telugu names are drafts for owner review. No nutrient numbers in this phase.

IFCT 2017 matching (item identity only, from the open @ifct2017 data package): **106 exact, 48 close, 2 different form, 28 none**.
- exact = same food/form; close = same plant/animal but a variety, cut or default pick among several IFCT rows (others listed in `ifct_alt_codes`); different form = IFCT only has another form (e.g. juice); none = no IFCT row.
- confidence: 143 verified-by-source (identity of the IFCT row only), 24 draft, 17 unsure.
- `verified-by-source` covers ONLY the IFCT identity/name/scientific-name match. Origin (native/introduced) and availability months are still draft knowledge, not source-verified (no `origin_sources` added because no source for them was opened).
- USDA FDC: no ids entered (`usda_fdc_id`/`usda_name` are null) - could not be verified, see Sources.
- `ifct_scientific_name` is IFCT own spelling (often outdated synonyms or typos); `scientific_name` keeps the current accepted name; `scientific_name_matches_ifct` is a plain string comparison, so false usually means synonym/typo, see notes.

| id | English | Telugu | group | IFCT code | IFCT name | match | confidence |
|---|---|---|---|---|---|---|---|
| rice | Rice | బియ్యం | cereals & millets | A015 | Rice, raw, milled | close | verified-by-source |
| wheat | Wheat | గోధుమ | cereals & millets | A020 | Wheat, whole | exact | verified-by-source |
| sorghum | Sorghum (jowar) | జొన్న | cereals & millets | A005 | Jowar | exact | verified-by-source |
| pearl_millet | Pearl millet (bajra) | సజ్జ | cereals & millets | A003 | Bajra | exact | verified-by-source |
| finger_millet | Finger millet (ragi) | రాగి | cereals & millets | A010 | Ragi | exact | verified-by-source |
| maize | Maize (corn) | మొక్కజొన్న | cereals & millets | A006 | Maize, dry | close | verified-by-source |
| foxtail_millet | Foxtail millet | కొర్రలు | cereals & millets | A017 | Varagu | close | unsure |
| little_millet | Little millet | సామలు | cereals & millets | A016 | Samai | exact | verified-by-source |
| kodo_millet | Kodo millet | అరికెలు | cereals & millets | - | - | none | draft |
| barnyard_millet | Barnyard millet | ఊదలు | cereals & millets | - | - | none | draft |
| browntop_millet | Browntop millet | అండు కొర్రలు | cereals & millets | - | - | none | unsure |
| proso_millet | Proso millet | వరిగెలు | cereals & millets | - | - | none | draft |
| barley | Barley | బార్లీ | cereals & millets | A004 | Barley | exact | verified-by-source |
| flattened_rice | Flattened rice (poha) | అటుకులు | cereals & millets | A011 | Rice flakes | exact | verified-by-source |
| semolina | Semolina (rava) | బొంబాయి రవ్వ | cereals & millets | A022 | Wheat, semolina | exact | verified-by-source |
| pigeon_pea | Pigeon pea (toor dal) | కందిపప్పు | pulses/dals (pappu) | B021 | Red gram, dal | exact | verified-by-source |
| green_gram | Green gram (moong) | పెసలు | pulses/dals (pappu) | B011 | Green gram, whole | close | verified-by-source |
| black_gram | Black gram (urad) | మినుములు | pulses/dals (pappu) | B004 | Black gram, whole | close | verified-by-source |
| bengal_gram | Bengal gram (chana dal) | శనగపప్పు | pulses/dals (pappu) | B001 | Bengal gram, dal | exact | verified-by-source |
| chickpea | Chickpea (kabuli) | కాబూలీ శనగలు | pulses/dals (pappu) | B002 | Bengal gram, whole | close | verified-by-source |
| masoor_dal | Masoor dal (red lentil) | మసూర్ పప్పు | pulses/dals (pappu) | B013 | Lentil dal | exact | verified-by-source |
| horse_gram | Horse gram | ఉలవలు | pulses/dals (pappu) | B012 | Horse gram, whole | exact | verified-by-source |
| cowpea | Cowpea (black-eyed pea) | బొబ్బర్లు | pulses/dals (pappu) | B005 | Cowpea, brown | close | verified-by-source |
| green_peas | Green peas (dried) | ఎండు బఠానీలు | pulses/dals (pappu) | B017 | Peas, dry | exact | verified-by-source |
| rajma | Rajma (kidney bean) | రాజ్మా | pulses/dals (pappu) | B019 | Rajmah, brown | close | verified-by-source |
| moth_bean | Moth bean | మోత్ బీన్స్ | pulses/dals (pappu) | B016 | Moth bean | exact | verified-by-source |
| soybean | Soybean | సోయాబీన్ | pulses/dals (pappu) | B024 | Soya bean, brown | close | verified-by-source |
| tomato | Tomato | టమాటా | vegetables (kura) | D075 | Tomato, ripe, hybrid | close | verified-by-source |
| brinjal | Brinjal (eggplant) | వంకాయ | vegetables (kura) | D031 | Brinjal - all varieties | exact | verified-by-source |
| okra | Okra (ladies finger) | బెండకాయ | vegetables (kura) | D056 | Ladies finger | exact | verified-by-source |
| ivy_gourd | Ivy gourd (tindora) | దొండకాయ | vegetables (kura) | D054 | Kovai, big | close | verified-by-source |
| ridge_gourd | Ridge gourd | బీరకాయ | vegetables (kura) | D068 | Ridge gourd | exact | verified-by-source |
| bottle_gourd | Bottle gourd | సొరకాయ | vegetables (kura) | D007 | Bottle gourd, elongate, pale green | close | verified-by-source |
| bitter_gourd | Bitter gourd | కాకరకాయ | vegetables (kura) | D004 | Bitter gourd, jagged, teeth ridges, elongate | close | verified-by-source |
| snake_gourd | Snake gourd | పొట్లకాయ | vegetables (kura) | D070 | Snake gourd, long, pale green | close | verified-by-source |
| spiny_gourd | Spiny gourd | ఆకాకరకాయ | vegetables (kura) | - | - | none | draft |
| ash_gourd | Ash gourd | బూడిద గుమ్మడికాయ | vegetables (kura) | D001 | Ash gourd | exact | verified-by-source |
| pumpkin | Pumpkin | గుమ్మడికాయ | vegetables (kura) | D066 | Pumpkin, orange, round | close | verified-by-source |
| cucumber | Cucumber | దోసకాయ | vegetables (kura) | D043 | Cucumber, green, elongate | close | verified-by-source |
| drumstick | Drumstick | మునగకాయ | vegetables (kura) | D046 | Drumstick | exact | verified-by-source |
| cluster_beans | Cluster beans | గోరుచిక్కుడు | vegetables (kura) | D039 | Cluster beans | exact | verified-by-source |
| broad_beans | Broad (flat) beans | చిక్కుడుకాయ | vegetables (kura) | D047 | Field beans, tender, broad | close | unsure |
| french_beans | French beans | బీన్స్ | vegetables (kura) | D049 | French beans, country | close | verified-by-source |
| capsicum | Capsicum (bell pepper) | క్యాప్సికం | vegetables (kura) | D033 | Capsicum, green | exact | verified-by-source |
| green_chilli | Green chilli | పచ్చిమిర్చి | vegetables (kura) | G008 | Chillies, green - all varieties | exact | verified-by-source |
| onion | Onion | ఉల్లిపాయ | vegetables (kura) | G017 | Onion, big | exact | verified-by-source |
| small_onion | Small onion (shallot) | చిన్న ఉల్లిపాయ | vegetables (kura) | G018 | Onion, small | exact | verified-by-source |
| spring_onion | Spring onion | ఉల్లికాడలు | vegetables (kura) | D058 | Onion, stalk | close | unsure |
| carrot | Carrot | క్యారెట్ | vegetables (kura) | F002 | Carrot, orange | close | verified-by-source |
| radish | Radish | ముల్లంగి | vegetables (kura) | F010 | Radish, elongate, white skin | close | verified-by-source |
| beetroot | Beetroot | బీట్‌రూట్ | vegetables (kura) | F001 | Beet root | exact | verified-by-source |
| cabbage | Cabbage | క్యాబేజీ | vegetables (kura) | C015 | Cabbage, green | exact | verified-by-source |
| cauliflower | Cauliflower | కాలీఫ్లవర్ | vegetables (kura) | D036 | Cauliflower | exact | verified-by-source |
| potato | Potato | బంగాళాదుంప | vegetables (kura) | F006 | Potato, brown skin, big | close | verified-by-source |
| sweet_potato | Sweet potato | చిలగడదుంప | vegetables (kura) | F013 | Sweet potato, brown skin | close | verified-by-source |
| elephant_foot_yam | Elephant foot yam | కంద | vegetables (kura) | F017 | Yam, elephant | exact | verified-by-source |
| colocasia | Colocasia (taro root) | చామదుంప | vegetables (kura) | F004 | Colocasia | exact | verified-by-source |
| tapioca | Tapioca (cassava) | కర్రపెండలం | vegetables (kura) | F015 | Tapioca | exact | verified-by-source |
| green_banana | Green banana (raw plantain) | అరటికాయ | vegetables (kura) | D063 | Plantain, green | exact | verified-by-source |
| banana_flower | Banana flower | అరటి పువ్వు | vegetables (kura) | D062 | Plantain, flower | exact | verified-by-source |
| raw_jackfruit | Raw jackfruit | పనస కాయ | vegetables (kura) | D051 | Jack fruit, raw | exact | verified-by-source |
| raw_mango | Raw mango | మామిడికాయ | vegetables (kura) | D057 | Mango, green, raw | exact | verified-by-source |
| mushroom | Mushroom (button) | పుట్టగొడుగులు | vegetables (kura) | J001 | Button mushroom, fresh | exact | verified-by-source |
| green_peas_2 | Green peas (fresh) | పచ్చి బఠానీ | vegetables (kura) | D061 | Peas, fresh | exact | verified-by-source |
| lemon_lime | Lemon / lime | నిమ్మకాయ | vegetables (kura) | E033 | Lemon, juice | different form | unsure |
| curry_leaves | Curry leaves | కరివేపాకు | vegetables - leafy greens | G010 | Curry leaves | exact | verified-by-source |
| coriander_leaves | Coriander leaves | కొత్తిమీర | vegetables - leafy greens | G009 | Coriander leaves | exact | verified-by-source |
| mint | Mint | పుదీనా | vegetables - leafy greens | G016 | Mint leaves | exact | verified-by-source |
| amaranth_leaves | Amaranth leaves | తోటకూర | vegetables - leafy greens | C002 | Amaranth leaves, green | close | verified-by-source |
| roselle_leaves | Roselle leaves (gongura) | గోంగూర | vegetables - leafy greens | C022 | Gogu leaves, green | exact | unsure |
| sorrel_leaves | Sorrel leaves (chukka kura) | చుక్కకూర | vegetables - leafy greens | C032 | Rumex leaves | close | unsure |
| spinach | Spinach | పాలకూర | vegetables - leafy greens | C033 | Spinach | exact | verified-by-source |
| fenugreek_leaves | Fenugreek leaves | మెంతికూర | vegetables - leafy greens | C020 | Fenugreek leaves | exact | verified-by-source |
| malabar_spinach | Malabar spinach | బచ్చలికూర | vegetables - leafy greens | C007 | Basella leaves | exact | verified-by-source |
| dwarf_copperleaf | Dwarf copperleaf (ponnaganti) | పొన్నగంటి కూర | vegetables - leafy greens | C029 | Ponnaganni | exact | verified-by-source |
| drumstick_leaves | Drumstick leaves | మునగాకు | vegetables - leafy greens | C019 | Drumstick leaves | exact | verified-by-source |
| colocasia_leaves | Colocasia leaves | చేమ ఆకు | vegetables - leafy greens | C018 | Colocasia leaves, green | exact | verified-by-source |
| agathi_leaves | Agathi leaves (avise) | అవిసె ఆకు | vegetables - leafy greens | C001 | Agathi leaves | exact | verified-by-source |
| mustard_greens | Mustard greens | ఆవాకు | vegetables - leafy greens | C026 | Mustard leaves | exact | verified-by-source |
| tender_tamarind_leaves | Tender tamarind leaves | చింతచిగురు | vegetables - leafy greens | C034 | Tamarind leaves, tender | exact | verified-by-source |
| dill_leaves | Dill leaves | సోయా కూర | vegetables - leafy greens | - | - | none | unsure |
| mango | Mango (ripe) | మామిడిపండు | fruits | E036 | Mango, ripe, banganapalli | close | verified-by-source |
| banana | Banana (ripe) | అరటిపండు | fruits | E009 | Banana, ripe, montham | close | verified-by-source |
| guava | Guava | జామపండు | fruits | E028 | Guava, white flesh | close | verified-by-source |
| papaya | Papaya | బొప్పాయి | fruits | E049 | Papaya, ripe | exact | verified-by-source |
| pomegranate | Pomegranate | దానిమ్మ | fruits | E055 | Pomegranate, maroon seeds | exact | verified-by-source |
| grapes | Grapes | ద్రాక్ష | fruits | E022 | Grapes, seeded, round, black | close | verified-by-source |
| sapota | Sapota (chikoo) | సపోటా | fruits | E060 | Sapota | exact | verified-by-source |
| custard_apple | Custard apple | సీతాఫలం | fruits | E016 | Custard apple | exact | verified-by-source |
| orange | Orange | నారింజ | fruits | E047 | Orange, pulp | close | unsure |
| sweet_lime | Sweet lime (mosambi) | బత్తాయి | fruits | E034 | Lime, sweet, pulp | exact | verified-by-source |
| jackfruit | Jackfruit (ripe) | పనసపండు | fruits | E030 | Jack fruit, ripe | exact | verified-by-source |
| watermelon | Watermelon | పుచ్చకాయ | fruits | E066 | Water melon, pale green | close | verified-by-source |
| muskmelon | Muskmelon | కర్బూజ | fruits | E046 | Musk melon, yellow flesh | close | verified-by-source |
| apple | Apple | ఆపిల్ | fruits | E001 | Apple, big | close | verified-by-source |
| pineapple | Pineapple | అనాస | fruits | E053 | Pineapple | exact | verified-by-source |
| coconut | Coconut (tender / fresh) | కొబ్బరి | fruits | H007 | Coconut, kernel, fresh | close | verified-by-source |
| dates | Dates | ఖర్జూరం | fruits | E017 | Dates, dry, pale brown | close | verified-by-source |
| amla | Amla (Indian gooseberry) | ఉసిరికాయ | fruits | E021 | Goosberry | exact | verified-by-source |
| jamun | Jamun (black plum) | నేరేడు పండు | fruits | E031 | Jambu fruit, ripe | close | unsure |
| palm_fruit | Palm fruit (ice apple) | తాటి ముంజలు | fruits | E048 | Palm fruit, tender | exact | verified-by-source |
| indian_jujube | Indian jujube (ber) | రేగు పండు | fruits | E068 | Zizyphus | close | unsure |
| wood_apple | Wood apple | వెలగపండు | fruits | E067 | Wood Apple | exact | verified-by-source |
| fig | Fig | అత్తిపండు | fruits | E020 | Fig | exact | verified-by-source |
| tamarind | Tamarind | చింతపండు | others | E064 | Tamarind, pulp | exact | verified-by-source |
| groundnut | Groundnut (peanut) | వేరుశనగ | nuts & seeds | H012 | Ground nut | exact | verified-by-source |
| cashew_nut | Cashew nut | జీడిపప్పు | nuts & seeds | H005 | Cashew nut | exact | verified-by-source |
| almond | Almond | బాదం పప్పు | nuts & seeds | H001 | Almond | exact | verified-by-source |
| pistachio | Pistachio | పిస్తా | nuts & seeds | H018 | Pistachio nuts | exact | verified-by-source |
| walnut | Walnut | వాల్‌నట్ | nuts & seeds | H021 | Walnut | exact | verified-by-source |
| sesame_seeds | Sesame seeds | నువ్వులు | nuts & seeds | H011 | Gingelly seeds, white | close | verified-by-source |
| flaxseed | Flaxseed | అవిసె గింజలు | nuts & seeds | H014 | Linseeds | exact | verified-by-source |
| sunflower_seeds | Sunflower seeds | పొద్దుతిరుగుడు గింజలు | nuts & seeds | H020 | Sunflower seeds | exact | verified-by-source |
| poppy_seeds | Poppy seeds | గసగసాలు | nuts & seeds | G032 | Poppy seeds | exact | verified-by-source |
| dry_coconut | Dry coconut (copra) | ఎండు కొబ్బరి | nuts & seeds | H006 | Coconut, kernal, dry | exact | verified-by-source |
| pumpkin_seeds | Pumpkin seeds | గుమ్మడి గింజలు | nuts & seeds | - | - | none | draft |
| niger_seeds | Niger seeds (nuga) | వెర్రి నువ్వులు | nuts & seeds | H015 | Niger seeds, black | close | verified-by-source |
| raisins | Raisins | ఎండు ద్రాక్ష | nuts & seeds | E057 | Raisins, dried, black | close | verified-by-source |
| groundnut_oil | Groundnut oil | వేరుశనగ నూనె | oils & fats | T005 | Groundnut oil | exact | verified-by-source |
| sesame_oil | Sesame oil (gingelly) | నువ్వుల నూనె | oils & fats | T004 | Gingelly oil | exact | verified-by-source |
| coconut_oil | Coconut oil | కొబ్బరి నూనె | oils & fats | T001 | Coconut oil | exact | verified-by-source |
| mustard_oil | Mustard oil | ఆవ నూనె | oils & fats | T006 | Mustard oil | exact | verified-by-source |
| sunflower_oil | Sunflower oil | పొద్దుతిరుగుడు నూనె | oils & fats | T012 | Sunflower oil | exact | verified-by-source |
| rice_bran_oil | Rice bran oil | తవుడు నూనె | oils & fats | T008 | Rice bran oil | exact | verified-by-source |
| palm_oil | Palm oil | పామాయిల్ | oils & fats | T007 | Palm oil | exact | verified-by-source |
| ghee | Ghee | నెయ్యి | oils & fats | T013 | Ghee | exact | verified-by-source |
| butter | Butter (white butter) | వెన్న | oils & fats | - | - | none | draft |
| dry_red_chilli | Dry red chilli | ఎండు మిర్చి | spices & condiments | G022 | Chillies, red | exact | verified-by-source |
| turmeric | Turmeric | పసుపు | spices & condiments | G033 | Turmeric powder | exact | verified-by-source |
| cumin | Cumin | జీలకర్ర | spices & condiments | G025 | Cumin seeds | exact | verified-by-source |
| coriander_seed | Coriander seed | ధనియాలు | spices & condiments | G024 | Coriander seeds | exact | verified-by-source |
| mustard_seed | Mustard seed | ఆవాలు | spices & condiments | H013 | Mustard seeds | close | unsure |
| fenugreek_seed | Fenugreek seed | మెంతులు | spices & condiments | G026 | Fenugreek seeds | exact | verified-by-source |
| black_pepper | Black pepper | మిరియాలు | spices & condiments | G031 | Pepper, black | exact | verified-by-source |
| cardamom | Cardamom | ఏలకులు | spices & condiments | G020 | Cardamom, green | exact | verified-by-source |
| clove | Clove | లవంగాలు | spices & condiments | G023 | Cloves | exact | verified-by-source |
| cinnamon | Cinnamon | దాల్చిన చెక్క | spices & condiments | - | - | none | draft |
| nutmeg | Nutmeg | జాజికాయ | spices & condiments | G028 | Nutmeg | exact | verified-by-source |
| mace | Mace | జాపత్రి | spices & condiments | G027 | Mace | exact | verified-by-source |
| ginger | Ginger | అల్లం | spices & condiments | G014 | Ginger, fresh | exact | verified-by-source |
| garlic | Garlic | వెల్లుల్లి | spices & condiments | G011 | Garlic, big clove | close | verified-by-source |
| asafoetida | Asafoetida | ఇంగువ | spices & condiments | G019 | Asafoetida | exact | verified-by-source |
| fennel_seed | Fennel seed | సోంపు | spices & condiments | - | - | none | draft |
| ajwain | Ajwain (carom) | వాము | spices & condiments | G029 | Omum | exact | verified-by-source |
| bay_leaf | Bay leaf (Indian cassia leaf) | బిర్యానీ ఆకు | spices & condiments | - | - | none | draft |
| star_anise | Star anise | స్టార్ అనీస్ | spices & condiments | - | - | none | draft |
| saffron | Saffron | కుంకుమ పువ్వు | spices & condiments | - | - | none | draft |
| long_pepper | Long pepper | పిప్పళ్లు | spices & condiments | G030 | Pippali | exact | verified-by-source |
| dried_ginger | Dried ginger | శొంఠి | spices & condiments | G014 | Ginger, fresh | different form | unsure |
| black_cumin_nigella | Black cumin / nigella | కలోంజి | spices & condiments | - | - | none | unsure |
| salt | Salt (common) | ఉప్పు | others | - | - | none | draft |
| water | Water | నీళ్లు | others | - | - | none | draft |
| black_salt | Black salt | నల్ల ఉప్పు | others | - | - | none | draft |
| cow_milk | Cow milk | ఆవు పాలు | dairy & eggs | L002 | Milk, whole, Cow | exact | verified-by-source |
| buffalo_milk | Buffalo milk | గేదె పాలు | dairy & eggs | L001 | Milk, whole, Buffalo | exact | verified-by-source |
| goat_milk | Goat milk | మేక పాలు | dairy & eggs | - | - | none | draft |
| curd | Curd (yogurt) | పెరుగు | dairy & eggs | - | - | none | draft |
| buttermilk | Buttermilk | మజ్జిగ | dairy & eggs | - | - | none | draft |
| paneer | Paneer | పనీర్ | dairy & eggs | L003 | Paneer | exact | verified-by-source |
| hen_egg | Hen egg | కోడి గుడ్డు | dairy & eggs | M001 | Egg, poultry, whole, raw | exact | verified-by-source |
| duck_egg | Duck egg | బాతు గుడ్డు | dairy & eggs | M012 | Egg, duck, whole, raw | exact | verified-by-source |
| quail_egg | Quail egg | పిట్ట గుడ్డు | dairy & eggs | M014 | Egg, quial, whole, raw | exact | verified-by-source |
| chicken | Chicken | కోడి మాంసం | meat/fish/poultry | N003 | Chicken, poultry, breast, skinless | close | verified-by-source |
| country_chicken | Country chicken (naati kodi) | నాటుకోడి | meat/fish/poultry | N008 | Country hen, thigh, with skin | close | verified-by-source |
| goat_meat | Goat meat (mutton) | మేక మాంసం | meat/fish/poultry | O001 | Goat, shoulder, meat | close | verified-by-source |
| sheep_meat | Sheep meat | గొర్రె మాంసం | meat/fish/poultry | O014 | Sheep, shoulder | close | verified-by-source |
| rohu | Rohu | రోహు | meat/fish/poultry | S006 | Rohu | exact | verified-by-source |
| catla | Catla | బొచ్చె | meat/fish/poultry | S002 | Catla | exact | verified-by-source |
| murrel | Murrel | కొర్రమీను | meat/fish/poultry | - | - | none | draft |
| seer_fish | Seer fish | వంజరం | meat/fish/poultry | P087 | Vanjaram | exact | verified-by-source |
| mackerel | Mackerel |  | meat/fish/poultry | P034 | Mackerel | exact | verified-by-source |
| sardine | Sardine |  | meat/fish/poultry | P071 | Sardine | exact | verified-by-source |
| prawns | Prawns | రొయ్యలు | meat/fish/poultry | Q008 | Tiger Prawns, orange | close | unsure |
| crab | Crab | పీతలు | meat/fish/poultry | Q005 | Mud crab | close | unsure |
| pomfret | Pomfret | చందువా | meat/fish/poultry | P057 | Pomfret, white | exact | verified-by-source |
| dried_fish | Dried fish | ఎండు చేప | meat/fish/poultry | - | - | none | draft |
| jaggery | Jaggery (cane) | బెల్లం | sugars & sweeteners | I001 | Jaggery, cane | exact | verified-by-source |
| palm_jaggery | Palm jaggery | తాటి బెల్లం | sugars & sweeteners | - | - | none | draft |
| sugar | Sugar (white) | పంచదార | sugars & sweeteners | - | - | none | draft |
| honey | Honey | తేనె | sugars & sweeteners | - | - | none | draft |
| rock_sugar | Rock sugar | పటిక బెల్లం | sugars & sweeteners | - | - | none | draft |
| coconut_milk | Coconut milk | కొబ్బరి పాలు | others | - | - | none | unsure |
| sago | Sago (sabudana) | సగ్గుబియ్యం | others | - | - | none | draft |
| sugarcane_juice | Sugarcane juice | చెరుకు రసం | others | I002 | Sugarcane, juice | exact | verified-by-source |

## Counts per group

- cereals & millets: 15
- pulses/dals (pappu): 12
- vegetables (kura): 38
- vegetables - leafy greens: 16
- fruits: 23
- others: 7
- nuts & seeds: 13
- oils & fats: 9
- spices & condiments: 23
- dairy & eggs: 9
- meat/fish/poultry: 14
- sugars & sweeteners: 5

## Ingredients with no IFCT row

kodo_millet, barnyard_millet, browntop_millet, proso_millet, spiny_gourd, dill_leaves, pumpkin_seeds, butter, cinnamon, fennel_seed, bay_leaf, star_anise, saffron, black_cumin_nigella, salt, water, black_salt, goat_milk, curd, buttermilk, murrel, dried_fish, palm_jaggery, sugar, honey, rock_sugar, coconut_milk, sago

## Sources used

- IFCT 2017 open data, @ifct2017/compositions 2.0.9 index.csv - https://unpkg.com/@ifct2017/compositions@2.0.9/index.csv (opened via tarball https://registry.npmjs.org/@ifct2017/compositions/-/compositions-2.0.9.tgz) - 528 foods, groups A-T; supplies ifct_code, ifct_name, ifct_scientific_name, ifct_group.
- @ifct2017/descriptions 2.0.7 - https://unpkg.com/@ifct2017/descriptions@2.0.7/index.csv - local names incl. Telugu, used to check names.
- @ifct2017/groups 2.0.12 - https://registry.npmjs.org/@ifct2017/groups/-/groups-2.0.12.tgz - food group names.
- @ifct2017/about README - https://cdn.jsdelivr.net/npm/@ifct2017/about@2.0.18/README.md - describes groups A-T.
- IFCT 2017 print edition PDF - https://nin.res.in/ebooks/IFCT2017.pdf - NOT opened (too large); NIN Hyderabad / ICMR.
- USDA FoodData Central - https://fdc.nal.usda.gov/ - not usable here (JavaScript app; API needs a key). No FDC id verified.
- Gongura (Wikipedia, secondary pointer) - https://en.wikipedia.org/wiki/Gongura - seen in search snippet only.

## Owner decisions applied

- bobbarlu and alasandalu = same ingredient (cowpea): one record `cowpea`, both names kept.
- anapakaya and sorakaya = same ingredient (bottle gourd): one record `bottle_gourd`, both names kept.
- pachipulusu is a dish (soupy stew with rice, raw vegetables boiled in raw tamarind juice), not a leaf: no ingredient record; first entry in `dishes_to_define.json`.

## Open questions for the owner

- Check the IFCT picks marked unsure: broad_beans (chikkudukaya), jamun, sorrel_leaves (chukkakura), roselle_leaves (gongura species), foxtail_millet, mustard_seed, orange, prawns, crab, spring_onion, indian_jujube.
- Several ingredients have many IFCT rows (mango 7, brinjal 21, grapes 6, ...): a default row was chosen, alternatives in `ifct_alt_codes`. Which variety should be the default?
- Items with no IFCT row (millets, cinnamon, fennel, salt, honey, sugar, curd, ...) need another source (USDA FDC or label data).
- Origins and availability months remain draft knowledge, not source-verified.
- All entries with "Telugu name uncertain" in notes need your review (see FOOD_NAMES_REVIEW.md); mackerel and sardine still lack Telugu names.
- Should processed items kept here (atukulu, rava, ghee, curd, paneer, jaggery, sugar, oils, saggubiyyam, dried fish) stay in the natural list?
- Dishes: 22 placeholders in dishes_to_define.json need definitions.
