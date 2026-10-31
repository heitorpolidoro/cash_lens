defmodule CashLens.MercadoLivre.OrderFileTest do
  use ExUnit.Case, async: true

  alias CashLens.MercadoLivre.OrderFile

  @ref_date ~D[2026-01-15]

  describe "parse/2" do
    test "parses Brazilian amounts and negates them" do
      json =
        Jason.encode!([
          %{
            "orderId" => "2000011234567890",
            "title" => "Fone Bluetooth",
            "priceStr" => "1.588,90",
            "dateStr" => "12 de dezembro de 2025",
            "url" => "https://example.com/1"
          },
          %{
            "orderId" => "2000011234567891",
            "title" => "Cabo USB",
            "priceStr" => "65,94",
            "dateStr" => "10 de janeiro de 2026",
            "url" => "https://example.com/2"
          }
        ])

      assert {:ok, %{orders: [o1, o2], skipped: 0}} =
               OrderFile.parse(json, reference_date: @ref_date)

      assert o1.key == "2000011234567890"
      assert Decimal.equal?(o1.amount, Decimal.new("-1588.90"))
      assert o1.date == ~D[2025-12-12]
      assert o1.description == "Fone Bluetooth (#2000011234567890)"

      assert o2.key == "2000011234567891"
      assert Decimal.equal?(o2.amount, Decimal.new("-65.94"))
      assert o2.date == ~D[2026-01-10]
      assert o2.description == "Cabo USB (#2000011234567891)"
    end

    test "resolves dates without year relative to reference date, including abbreviated months and December in January" do
      json =
        Jason.encode!([
          %{
            "orderId" => "1001",
            "title" => "No mesmo mês antes da ref",
            "priceStr" => "10,00",
            "dateStr" => "15 de jan."
          },
          %{
            "orderId" => "1002",
            "title" => "No mesmo mês depois da ref",
            "priceStr" => "20,00",
            "dateStr" => "16 de janeiro"
          },
          %{
            "orderId" => "1003",
            "title" => "Dezembro visto em janeiro",
            "priceStr" => "30,00",
            "dateStr" => "28 de dez."
          },
          %{
            "orderId" => "1004",
            "title" => "Junho abreviado",
            "priceStr" => "40,00",
            "dateStr" => "7 de junho"
          },
          %{
            "orderId" => "1005",
            "title" => "Fevereiro abreviado",
            "priceStr" => "50,00",
            "dateStr" => "24 de fev."
          }
        ])

      assert {:ok, %{orders: [o1, o2, o3, o4, o5], skipped: 0}} =
               OrderFile.parse(json, reference_date: ~D[2026-01-15])

      assert o1.date == ~D[2026-01-15]
      assert o2.date == ~D[2025-01-16]
      assert o3.date == ~D[2025-12-28]
      assert o4.date == ~D[2025-06-07]
      assert o5.date == ~D[2025-02-24]
    end

    test "preserves -pN split-payment keys as distinct orders and deduplicates repeated keys" do
      json =
        Jason.encode!([
          %{
            "orderId" => "2000011112223334",
            "title" => "Notebook",
            "priceStr" => "1.200,00",
            "dateStr" => "6 de fevereiro de 2025"
          },
          %{
            "orderId" => "2000011112223334-p2",
            "title" => "Notebook",
            "priceStr" => "388,90",
            "dateStr" => "6 de fevereiro de 2025"
          },
          %{
            "orderId" => "2000011112223334",
            "title" => "Notebook duplicado",
            "priceStr" => "1.200,00",
            "dateStr" => "6 de fevereiro de 2025"
          }
        ])

      assert {:ok, %{orders: [o1, o2], skipped: 0}} =
               OrderFile.parse(json, reference_date: @ref_date)

      assert o1.key == "2000011112223334"
      assert o1.description == "Notebook (#2000011112223334)"
      assert Decimal.equal?(o1.amount, Decimal.new("-1200.00"))

      assert o2.key == "2000011112223334-p2"
      assert o2.description == "Notebook (#2000011112223334-p2)"
      assert Decimal.equal?(o2.amount, Decimal.new("-388.90"))
    end

    test "skips entries with zero/unparseable amount or unparseable date and counts them" do
      json =
        Jason.encode!([
          %{
            "orderId" => "valid-1",
            "title" => "Item Válido",
            "priceStr" => "50,00",
            "dateStr" => "5 de março de 2025"
          },
          %{
            "orderId" => "zero-1",
            "title" => "Produto Mercado Livre",
            "priceStr" => "0,00",
            "dateStr" => "5 de março de 2025"
          },
          %{
            "orderId" => "bad-date-1",
            "title" => "Sem Data",
            "priceStr" => "25,00",
            "dateStr" => "Data não encontrada"
          },
          %{
            "orderId" => "bad-month-1",
            "title" => "Mês Inválido",
            "priceStr" => "25,00",
            "dateStr" => "10 de xyz de 2025"
          },
          %{
            "orderId" => "bad-price-1",
            "title" => "Preço Inválido",
            "priceStr" => "abc",
            "dateStr" => "10 de abril de 2025"
          }
        ])

      assert {:ok, %{orders: [valid], skipped: 4}} =
               OrderFile.parse(json, reference_date: @ref_date)

      assert valid.key == "valid-1"
    end

    test "returns error for malformed JSON or non-array of objects" do
      assert {:error, :invalid_json} =
               OrderFile.parse("{not valid json", reference_date: @ref_date)

      assert {:error, :invalid_format} = OrderFile.parse("{\"a\": 1}", reference_date: @ref_date)
      assert {:error, :invalid_format} = OrderFile.parse("[1, 2, 3]", reference_date: @ref_date)
    end
  end
end
