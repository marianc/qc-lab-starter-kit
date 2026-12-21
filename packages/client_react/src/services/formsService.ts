import apiClient from './apiClient';
import type { 
  FormDto, 
  FormDetailDto, 
  CreateFormDto, 
  UpdateFormDto, 
  FormParamValueDto, 
  ReorderFormParamValueDto, 
  BatchUpdateFormParamValueDto, 
  CreateFormParamValueDto, 
  UpdateFormParamValueDto, 
  FormActionDto 
} from '../types/form';
import type { IdDto } from '../types/models';

const formsService = {
  async getAllForms(): Promise<FormDto[]> {
    const response = await apiClient.get<FormDto[]>('api/forms');
    return response.data;
  },

  async getForm(id: number): Promise<FormDetailDto> {
    const response = await apiClient.get<FormDetailDto>(`api/forms/${id}`);
    return response.data;
  },

  async createForm(dto: CreateFormDto): Promise<IdDto> {
    const response = await apiClient.post<IdDto>('api/forms', dto);
    return response.data;
  },

  async updateForm(id: number, dto: UpdateFormDto): Promise<void> {
    await apiClient.put(`api/forms/${id}`, dto);
  },

  async getFormParamValues(id: number): Promise<FormParamValueDto[]> {
    const response = await apiClient.get<FormParamValueDto[]>(`api/forms/${id}/params`);
    return response.data;
  },

  async reorderFormParamValues(id: number, reorderedParams: ReorderFormParamValueDto[]): Promise<void> {
    await apiClient.put(`api/forms/${id}/params/reorder`, reorderedParams);
  },

  async batchUpdateFormParamValues(id: number, paramsData: BatchUpdateFormParamValueDto[]): Promise<void> {
    await apiClient.put(`api/forms/${id}/params/batch-update`, paramsData);
  },

  async addFormParamValue(id: number, dto: CreateFormParamValueDto): Promise<IdDto> {
    const response = await apiClient.post<IdDto>(`api/forms/${id}/params`, dto);
    return response.data;
  },

  async updateFormParamValue(id: number, testId: number, keyIdx: number, dto: UpdateFormParamValueDto): Promise<void> {
    await apiClient.put(`api/forms/${id}/params/${testId}/${keyIdx}`, dto);
  },

  async deleteFormParamValue(id: number, testId: number, keyIdx: number): Promise<void> {
    await apiClient.delete(`api/forms/${id}/params/${testId}/${keyIdx}`);
  },

  async submitForm(id: number, dto: FormActionDto): Promise<void> {
    await apiClient.put(`api/forms/${id}/submit`, dto);
  },

  async validateForm(id: number, dto: FormActionDto): Promise<void> {
    await apiClient.put(`api/forms/${id}/validate`, dto);
  },

  async cancelForm(id: number, dto: FormActionDto): Promise<void> {
    await apiClient.put(`api/forms/${id}/cancel`, dto);
  },

  async reactivateForm(id: number): Promise<void> {
    await apiClient.put(`api/forms/${id}/reactivate`, {});
  },

  async duplicateForm(id: number, dto: FormActionDto): Promise<IdDto> {
    const response = await apiClient.post<IdDto>(`api/forms/${id}/duplicate`, dto);
    return response.data;
  },

  async validateFormula(formId: number, testId: number, isCalculated: boolean, formula: string | null, keyIdx: number = 0): Promise<void> {
    const url = `api/validate/formula?formId=${formId}&testId=${testId}&isCalculated=${isCalculated}&keyIdx=${keyIdx}&formula=${encodeURIComponent(formula ?? "")}`;
    const response = await apiClient.get<{ valid: boolean; msg?: string }>(url);
    if (!response.data.valid) {
      throw new Error(response.data.msg ?? "Invalid formula.");
    }
  },

  async validateCondition(condition: string): Promise<void> {
    await apiClient.post<void>('api/forms/validate-condition', JSON.stringify(condition));
  }
};

export default formsService;
