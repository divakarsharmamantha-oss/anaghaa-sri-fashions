-- Draft catalogue category corrections for verified existing designs.
-- Safe to apply once approved; this migration does not create sales or change stock.
update public.products
set subcategory = 'Silk Pattu Banarasi Sarees'
where design_code = 'ASF-036'
  and category = 'Sarees';

update public.products
set subcategory = 'Design Sarees'
where design_code = 'ASF-044'
  and category = 'Sarees';
