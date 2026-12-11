# Scope — MiniMart System 1
 
## Nguồn dữ liệu
 
```mermaid
erDiagram
    customers ||--o{ orders : "đặt"
    stores ||--o{ orders : "nhận"
    orders ||--|{ order_items : "gồm"
    products ||--o{ order_items : "nằm trong"
    customers ||--o{ carts : "tạo"
    carts ||--|{ cart_items : "chứa"
    products ||--o{ cart_items : "được thêm vào"
    carts |o--o| orders : "chuyển thành"
    orders ||--o| shipments : "được giao qua"
    order_items ||--o{ delivery_claims : "bị khiếu nại"
 
    customers {
        bigint customer_id PK
        text full_name
        text email
        text city "SCD2 ở warehouse"
        timestamptz created_at
        timestamptz updated_at
    }
    stores {
        bigint store_id PK
        text store_name
        text city
        text country
        text timezone "IANA, vd Australia/Sydney"
    }
    orders {
        bigint order_id PK
        bigint customer_id FK
        bigint store_id FK
        timestamptz order_ts "lưu UTC"
        text status "có giá trị cancelled"
        text currency "AUD hoặc VND"
        timestamptz updated_at
    }
    order_items {
        bigint order_id PK, FK
        bigint product_id PK, FK
        int quantity
        numeric unit_price "theo orders.currency"
        numeric discount_amount "theo orders.currency"
    }
    products {
        bigint product_id PK
        text product_name
        text category
        numeric price "giá niêm yết AUD"
    }
    carts {
        bigint cart_id PK
        bigint customer_id FK
        bigint converted_order_id FK "NULL nếu chưa thành đơn"
        timestamptz created_at
        timestamptz updated_at
    }
    cart_items {
        bigint cart_id PK, FK
        bigint product_id PK, FK
        int quantity
        timestamptz added_at
    }
    shipments {
        bigint shipment_id PK
        bigint order_id FK, UK "1 đơn = 1 lần giao"
        text carrier
        timestamptz shipped_at
        date promised_date "ngày địa phương"
        timestamptz delivered_at "NULL khi chưa giao"
        text status
        timestamptz updated_at
    }
    delivery_claims {
        bigint claim_id PK
        bigint order_id FK
        bigint product_id FK
        int quantity
        text reason "damaged, missing, wrong_item"
        timestamptz reported_at
    }
```
 
| Bảng | Nguồn | Phục vụ câu |
|---|---|---|
| customers, stores, orders, order_items, products | PostgreSQL OLTP | 1, 2, 4, 5 |
| carts, cart_items | PostgreSQL OLTP | 3 |
| shipments | API đối tác giao hàng (Faker xuất JSON có phân trang) | 4, 5 |
| delivery_claims | File CSV hệ thống CSKH xuất mỗi ngày | 5 |
| fx_rates | dbt seed `fx_rates.csv` (rate_date, currency, rate_to_aud) | 1 |
 
## Câu hỏi nghiệp vụ (đã viết lại cho đo được)
 
### Câu 1 — Doanh thu thuần theo ngày
 
Doanh thu thuần quy đổi AUD mỗi ngày, theo cửa hàng và danh mục.
 
- Doanh thu thuần của một dòng = `quantity × unit_price − discount_amount`, tính bằng tiền tệ của đơn.
- Quy đổi AUD bằng tỷ giá trong `fx_rates` của ngày đặt hàng.
- Bỏ các đơn có `status = 'cancelled'`.
- Ngày = `order_ts` đổi sang `stores.timezone` rồi lấy phần ngày.
- Ngày không có đơn hiện doanh thu 0 (dùng date spine).
 
### Câu 2 — Tỷ lệ khách quay lại trong 90 ngày
 
Trong số khách có đơn đầu tiên (không hủy) ở tháng M, bao nhiêu % có đơn thứ hai (không hủy) trong vòng 90 ngày?
 
- Chỉ tính các cohort đã đủ 90 ngày quan sát.
- Đếm khách bằng `customer_id` (natural key), không đếm bằng `customer_key` của SCD2.
 
### Câu 3 — Tỷ lệ bỏ giỏ theo sản phẩm
 
Mỗi tháng, với mỗi sản phẩm: tỷ lệ bỏ giỏ = số lần thêm vào giỏ bị bỏ / tổng số lần thêm vào giỏ.
 
- Một lần thêm vào giỏ = một dòng `cart_items`.
- Lần thêm đó **không bị bỏ** khi cả hai điều kiện đúng: giỏ thành đơn trong vòng 24 giờ kể từ `added_at`, **và** sản phẩm đó có trong `order_items` của đơn ấy. Các trường hợp còn lại là bị bỏ.
- Loại các lần thêm vào giỏ chưa đủ 24 giờ quan sát tính đến thời điểm chạy pipeline.
 
### Câu 4 — Giao hàng đúng hạn
 
% đơn đã giao đúng hạn, theo tuần, thành phố và hãng vận chuyển; kèm số ngày trễ trung bình của các đơn trễ.
 
- Đúng hạn: ngày giao (`delivered_at` đổi sang `stores.timezone`) ≤ `promised_date`.
- Mẫu số: chỉ các đơn đã giao (`delivered_at` khác NULL). Đơn hủy và đơn đang giao không nằm trong mẫu số.
- Thành phố = thành phố của khách **tại thời điểm đặt hàng**, lấy từ `dim_customer` SCD2 bằng point-in-time join theo `order_ts`.
- Tuần = tuần của ngày giao thực tế, bắt đầu từ thứ Hai.
 
### Câu 5 — Tỷ lệ hư hỏng khi giao
 
Mỗi tháng, theo sản phẩm/danh mục và hãng vận chuyển: tỷ lệ hư = số lượng bị báo hư khi nhận / số lượng đã giao.
 
- Tử số: tổng `delivery_claims.quantity` có `reason = 'damaged'`.
- Mẫu số: tổng `order_items.quantity` của các đơn đã giao.
- Cả tử số và mẫu số gắn vào **tháng giao của đơn**, không theo tháng `reported_at`.
- Drill-across: tổng hợp fact khiếu nại và fact dòng hàng về cùng mức (sản phẩm × hãng vận chuyển × tháng) rồi mới join.
 
## Grain các fact table
 
## Giả định
 
**Tiền tệ và giá**
 
- Cửa hàng ở Sydney bán bằng AUD, cửa hàng ở TP.HCM bán bằng VND. `orders.currency` là tiền tệ của cửa hàng nhận đơn.
- `fx_rates.csv` có tỷ giá theo ngày, AUD có `rate_to_aud = 1`. Ngày thiếu tỷ giá (cuối tuần, ngày lễ) dùng tỷ giá gần nhất trước đó.
- `products.price` là giá niêm yết bằng AUD, chỉ để tham khảo. Doanh thu luôn tính từ `order_items.unit_price`.
- `discount_amount` là tổng giảm giá của cả dòng (không phải mỗi đơn vị), cùng tiền tệ với đơn, nằm trong khoảng `0 ≤ discount_amount ≤ quantity × unit_price`.
 
**Thời gian**
 
- Mọi cột `timestamptz` lưu theo UTC. Ngày và tuần nghiệp vụ tính theo `stores.timezone`.
- Giỏ chưa thành đơn không gắn với cửa hàng, nên tháng ở câu 3 tính theo `added_at` giờ UTC. Sai lệch chỉ xảy ra vài giờ quanh ranh giới tháng.
 
**Khách hàng và SCD2**
 
- Khách được nhận diện bằng `customer_id` khi đếm.
- Địa chỉ giao hàng = thành phố của khách tại thời điểm đặt hàng.
- SCD2 chỉ có lịch sử kể từ lần snapshot đầu tiên. Vì vậy Faker sinh dữ liệu theo từng ngày mô phỏng (có khách đổi thành phố), và snapshot chạy sau mỗi ngày.
 
**Giỏ hàng**
 
- `cart_items` chỉ ghi lần thêm vào giỏ, không ghi việc xóa khỏi giỏ. Việc xóa được suy ra bằng cách đối chiếu với `order_items` của đơn được tạo từ giỏ đó.
- Mỗi sản phẩm xuất hiện tối đa một lần trong một giỏ; thêm lại thì tăng `quantity`.
 
**Giao hàng và khiếu nại**
 
- 1 đơn = 1 lần giao (`shipments.order_id` là duy nhất). Đơn hủy không có shipment.
- Khiếu nại có thể đến trễ tối đa 14 ngày sau khi giao. Một tháng chỉ được coi là chốt số liệu câu 5 sau 14 ngày kể từ cuối tháng.
- "Hư" nghĩa là "bị báo hư khi nhận". Dữ liệu không phân biệt hư do đóng gói ở kho hay do vận chuyển.
 
## Phạm vi theo vòng
 # Scope — MiniMart System 1
 
## Nguồn dữ liệu
 
```mermaid
erDiagram
    customers ||--o{ orders : "đặt"
    stores ||--o{ orders : "nhận"
    orders ||--|{ order_items : "gồm"
    products ||--o{ order_items : "nằm trong"
    customers ||--o{ carts : "tạo"
    carts ||--|{ cart_items : "chứa"
    products ||--o{ cart_items : "được thêm vào"
    carts |o--o| orders : "chuyển thành"
    orders ||--o| shipments : "được giao qua"
    order_items ||--o{ delivery_claims : "bị khiếu nại"
 
    customers {
        bigint customer_id PK
        text full_name
        text email
        text city "SCD2 ở warehouse"
        timestamptz created_at
        timestamptz updated_at
    }
    stores {
        bigint store_id PK
        text store_name
        text city
        text country
        text timezone "IANA, vd Australia/Sydney"
    }
    orders {
        bigint order_id PK
        bigint customer_id FK
        bigint store_id FK
        timestamptz order_ts "lưu UTC"
        text status "có giá trị cancelled"
        text currency "AUD hoặc VND"
        timestamptz updated_at
    }
    order_items {
        bigint order_id PK, FK
        bigint product_id PK, FK
        int quantity
        numeric unit_price "theo orders.currency"
        numeric discount_amount "theo orders.currency"
    }
    products {
        bigint product_id PK
        text product_name
        text category
        numeric price "giá niêm yết AUD"
    }
    carts {
        bigint cart_id PK
        bigint customer_id FK
        bigint converted_order_id FK "NULL nếu chưa thành đơn"
        timestamptz created_at
        timestamptz updated_at
    }
    cart_items {
        bigint cart_id PK, FK
        bigint product_id PK, FK
        int quantity
        timestamptz added_at
    }
    shipments {
        bigint shipment_id PK
        bigint order_id FK, UK "1 đơn = 1 lần giao"
        text carrier
        timestamptz shipped_at
        date promised_date "ngày địa phương"
        timestamptz delivered_at "NULL khi chưa giao"
        text status
        timestamptz updated_at
    }
    delivery_claims {
        bigint claim_id PK
        bigint order_id FK
        bigint product_id FK
        int quantity
        text reason "damaged, missing, wrong_item"
        timestamptz reported_at
    }
```
 
| Bảng | Nguồn | Phục vụ câu |
|---|---|---|
| customers, stores, orders, order_items, products | PostgreSQL OLTP | 1, 2, 4, 5 |
| carts, cart_items | PostgreSQL OLTP | 3 |
| shipments | API đối tác giao hàng (Faker xuất JSON có phân trang) | 4, 5 |
| delivery_claims | File CSV hệ thống CSKH xuất mỗi ngày | 5 |
| fx_rates | dbt seed `fx_rates.csv` (rate_date, currency, rate_to_aud) | 1 |
 
## Câu hỏi nghiệp vụ (đã viết lại cho đo được)
 
### Câu 1 — Doanh thu thuần theo ngày
 
Doanh thu thuần quy đổi AUD mỗi ngày, theo cửa hàng và danh mục.
 
- Doanh thu thuần của một dòng = `quantity × unit_price − discount_amount`, tính bằng tiền tệ của đơn.
- Quy đổi AUD bằng tỷ giá trong `fx_rates` của ngày đặt hàng.
- Bỏ các đơn có `status = 'cancelled'`.
- Ngày = `order_ts` đổi sang `stores.timezone` rồi lấy phần ngày.
- Ngày không có đơn hiện doanh thu 0 (dùng date spine).
 
### Câu 2 — Tỷ lệ khách quay lại trong 90 ngày
 
Trong số khách có đơn đầu tiên (không hủy) ở tháng M, bao nhiêu % có đơn thứ hai (không hủy) trong vòng 90 ngày?
 
- Chỉ tính các cohort đã đủ 90 ngày quan sát.
- Đếm khách bằng `customer_id` (natural key), không đếm bằng `customer_key` của SCD2.
 
### Câu 3 — Tỷ lệ bỏ giỏ theo sản phẩm
 
Mỗi tháng, với mỗi sản phẩm: tỷ lệ bỏ giỏ = số lần thêm vào giỏ bị bỏ / tổng số lần thêm vào giỏ.
 
- Một lần thêm vào giỏ = một dòng `cart_items`.
- Lần thêm đó **không bị bỏ** khi cả hai điều kiện đúng: giỏ thành đơn trong vòng 24 giờ kể từ `added_at`, **và** sản phẩm đó có trong `order_items` của đơn ấy. Các trường hợp còn lại là bị bỏ.
- Loại các lần thêm vào giỏ chưa đủ 24 giờ quan sát tính đến thời điểm chạy pipeline.
 
### Câu 4 — Giao hàng đúng hạn
 
% đơn đã giao đúng hạn, theo tuần, thành phố và hãng vận chuyển; kèm số ngày trễ trung bình của các đơn trễ.
 
- Đúng hạn: ngày giao (`delivered_at` đổi sang `stores.timezone`) ≤ `promised_date`.
- Mẫu số: chỉ các đơn đã giao (`delivered_at` khác NULL). Đơn hủy và đơn đang giao không nằm trong mẫu số.
- Thành phố = thành phố của khách **tại thời điểm đặt hàng**, lấy từ `dim_customer` SCD2 bằng point-in-time join theo `order_ts`.
- Tuần = tuần của ngày giao thực tế, bắt đầu từ thứ Hai.
 
### Câu 5 — Tỷ lệ hư hỏng khi giao
 
Mỗi tháng, theo sản phẩm/danh mục và hãng vận chuyển: tỷ lệ hư = số lượng bị báo hư khi nhận / số lượng đã giao.
 
- Tử số: tổng `delivery_claims.quantity` có `reason = 'damaged'`.
- Mẫu số: tổng `order_items.quantity` của các đơn đã giao.
- Cả tử số và mẫu số gắn vào **tháng giao của đơn**, không theo tháng `reported_at`.
- Drill-across: tổng hợp fact khiếu nại và fact dòng hàng về cùng mức (sản phẩm × hãng vận chuyển × tháng) rồi mới join.
 
## Grain các fact table


| Fact | Business process | Grain (1 dòng =) | Khóa tự nhiên | Phục vụ câu |
|---|---|---|---|---|
| fct_order_lines | Đặt hàng | 1 sản phẩm trong 1 đơn hàng | (order_id, product_id) | 1, 2, 5 |
| fct_cart_additions | Thêm vào giỏ | 1 sản phẩm được thêm vào 1 giỏ | (cart_id, product_id) | 3 |
| fct_shipments | Giao hàng | 1 lần giao (= 1 đơn hàng) | shipment_id | 4, 5 |
| fct_delivery_claims | Khiếu nại giao hàng | 1 khiếu nại | claim_id | 5 |

Câu 5 lấy tử số từ fct_delivery_claims và mẫu số từ fct_order_lines,
nên phải gom cả hai về cùng mức (sản phẩm × hãng × tháng giao) rồi mới join.

 
## Giả định
 
**Tiền tệ và giá**
 
- Cửa hàng ở Sydney bán bằng AUD, cửa hàng ở TP.HCM bán bằng VND. `orders.currency` là tiền tệ của cửa hàng nhận đơn.
- `fx_rates.csv` có tỷ giá theo ngày, AUD có `rate_to_aud = 1`. Ngày thiếu tỷ giá (cuối tuần, ngày lễ) dùng tỷ giá gần nhất trước đó.
- `products.price` là giá niêm yết bằng AUD, chỉ để tham khảo. Doanh thu luôn tính từ `order_items.unit_price`.
- `discount_amount` là tổng giảm giá của cả dòng (không phải mỗi đơn vị), cùng tiền tệ với đơn, nằm trong khoảng `0 ≤ discount_amount ≤ quantity × unit_price`.
 
**Thời gian**
 
- Mọi cột `timestamptz` lưu theo UTC. Ngày và tuần nghiệp vụ tính theo `stores.timezone`.
- Giỏ chưa thành đơn không gắn với cửa hàng, nên tháng ở câu 3 tính theo `added_at` giờ UTC. Sai lệch chỉ xảy ra vài giờ quanh ranh giới tháng.
 
**Khách hàng và SCD2**
 
- Khách được nhận diện bằng `customer_id` khi đếm.
- Địa chỉ giao hàng = thành phố của khách tại thời điểm đặt hàng.
- SCD2 chỉ có lịch sử kể từ lần snapshot đầu tiên. Vì vậy Faker sinh dữ liệu theo từng ngày mô phỏng (có khách đổi thành phố), và snapshot chạy sau mỗi ngày.
 
**Giỏ hàng**
 
- `cart_items` chỉ ghi lần thêm vào giỏ, không ghi việc xóa khỏi giỏ. Việc xóa được suy ra bằng cách đối chiếu với `order_items` của đơn được tạo từ giỏ đó.
- Mỗi sản phẩm xuất hiện tối đa một lần trong một giỏ; thêm lại thì tăng `quantity`.
 
**Giao hàng và khiếu nại**
 
- 1 đơn = 1 lần giao (`shipments.order_id` là duy nhất). Đơn hủy không có shipment.
- Khiếu nại có thể đến trễ tối đa 14 ngày sau khi giao. Một tháng chỉ được coi là chốt số liệu câu 5 sau 14 ngày kể từ cuối tháng.
- "Hư" nghĩa là "bị báo hư khi nhận". Dữ liệu không phân biệt hư do đóng gói ở kho hay do vận chuyển.
 
## Phạm vi theo vòng

Nguyên tắc: mỗi vòng chạy trọn một lượt Faker → extractor → raw → dbt → test cho một câu hỏi.
Vòng sau thêm nguồn và model mới, không viết lại vòng trước. README cập nhật sau mỗi vòng.

### Vòng 1 — Câu 1: Doanh thu thuần theo ngày
- **Nguồn mới:** customers, products, stores, orders, order_items (PostgreSQL); seed fx_rates.csv.
- **Faker:** sinh dữ liệu theo từng ngày mô phỏng: khách mới, đơn mới, một phần đơn chuyển sang cancelled (cập nhật updated_at). Cửa hàng ở cả Sydney (AUD) và TP.HCM (VND).
- **Ingestion:** extractor Python nạp vào schema raw, kèm cột _ingested_at, _run_id.
  orders nạp incremental theo watermark updated_at, lưu ở bảng ops.ingestion_state.
  order_items lấy theo các đơn vừa thay đổi. products, stores nạp toàn bộ mỗi lần.
- **dbt:** stg cho 5 bảng; int_order_lines__enriched; dim_product, dim_store, dim_date; fct_order_lines; mart daily_revenue.
- **Luyện:** Docker Compose, watermark + upsert, múi giờ, as-of join tỷ giá, date spine, generic tests, GitHub Actions chạy lint + pytest.
- **Hoàn thành khi:** docker compose up → chạy pipeline → daily_revenue có số, mọi test xanh; chạy lại lần hai không sinh dòng trùng; số dòng raw.order_items khớp với fct_order_lines.

### Vòng 2 — Câu 2: Tỷ lệ khách quay lại trong 90 ngày
- **Nguồn mới:** không. Faker thêm việc khách đổi thành phố theo thời gian.
- **dbt:** snapshot customers → dim_customer (SCD2); fct_order_lines thêm customer_key bằng point-in-time join theo order_ts; int_orders; mart customer_retention_90d.
- **Luyện:** SCD2, dbt snapshot, point-in-time join, natural key vs surrogate key, right-censoring.
- **Test:** singular test: mỗi customer_id có đúng 1 dòng hiện hành, các khoảng valid_from–valid_to không chồng lấn.
- **Hoàn thành khi:** khách đổi thành phố có 2 dòng trong dim_customer; tỷ lệ chỉ hiện cho các cohort đủ 90 ngày quan sát.

### Vòng 3 — Câu 4: Giao hàng đúng hạn
- **Nguồn mới:** shipments, qua một API giả lập chạy local. API trả JSON có phân trang và thỉnh thoảng trả lỗi 429/500.
- **Ingestion:** extractor API có pagination, retry với backoff, watermark updated_at.
- **dbt:** dim_carrier; fct_shipments (accumulating snapshot, incremental merge theo shipment_id); mart on_time_delivery_weekly.
- **Luyện:** API ingestion, retry, accumulating snapshot, role-playing date; dùng lại dim_customer SCD2 của vòng 2 để lấy thành phố.
- **Test:** delivered_at ≥ shipped_at; source freshness cho shipments; pytest cho logic pagination và retry.
- **Hoàn thành khi:** đơn đổi trạng thái thì fct_shipments cập nhật dòng cũ, không thêm dòng mới.

### Vòng 4 — Câu 5: Tỷ lệ hư hỏng khi giao
- **Nguồn mới:** delivery_claims, file CSV mỗi ngày trong thư mục landing. Khiếu nại đến trễ 0–14 ngày sau khi giao.
- **Ingestion:** ghi lại tên các file đã nạp vào bảng ops để chạy lại không nạp trùng; đọc file với encoding UTF-8.
- **dbt:** fct_delivery_claims; mart damage_rate_monthly (drill-across).
- **Luyện:** nạp file idempotent, late-arriving data, drill-across.
- **Test:** mỗi claim trỏ tới một dòng order_items có thật; số lượng khiếu nại ≤ số lượng đã mua.
- **Hoàn thành khi:** số liệu một tháng thay đổi khi claim đến muộn được nạp, và không đổi nữa sau mốc 14 ngày.

### Vòng 5 — Câu 3: Tỷ lệ bỏ giỏ
- **Nguồn mới:** carts, cart_items (PostgreSQL).
- **Faker:** có giỏ thành đơn, có giỏ bị bỏ; có giỏ thành đơn nhưng một số sản phẩm đã bị bỏ ra trước khi đặt.
- **dbt:** fct_cart_additions (incremental, lookback 48 giờ); mart cart_abandonment_monthly.
- **Luyện:** incremental model có lookback, cột cờ tính từ nhiều bảng, censoring.
- **Hoàn thành khi:** một giỏ chuyển thành đơn ở lần chạy sau thì is_abandoned của các dòng liên quan đổi đúng.
 